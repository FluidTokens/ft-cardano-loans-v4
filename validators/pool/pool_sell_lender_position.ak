use aiken/builtin
use aiken/collection/dict
use aiken/collection/list.{length}
use aiken/crypto
use aiken/interval.{Finite, Interval}
use aiken/math.{min}
use aiken/math/rational
use cardano/address.{Address, Credential, Script}
use cardano/assets.{Value, add, flatten, quantity_of}
use cardano/transaction.{
  InlineDatum, Input, Output, Redeemer, ScriptPurpose, Transaction,
}
use fluidtokens/constants
use fluidtokens/finance.{
  get_needed_collateral_with_oracles, get_needed_collateral_without_oracles,
  get_remaining_debt,
}
use fluidtokens/oracle.{retrieve_oracle_data}
use fluidtokens/types/general.{
  InterestOnRemainingPrincipal, PerpetualLoan,
  PrincipalAndInterestOnInstallments, RepaymentMode,
}
use fluidtokens/types/loan.{LoanDatum} as l
use fluidtokens/types/pool.{
  PoolDatum, PoolSellLenderPositionActionWithdrawRedeemer, SellingLenderBondInfo,
}
use fluidtokens/utils.{safe_list_at, validity_range_within_an_hour}
use smart_tokens/utils.{get_inputs_from_smart_credential} as st_utils

validator pool_sell_lender_position_action(
  configNFTPolicyId: ByteArray,
  configNFTAssetName: ByteArray,
) {
  withdraw(
    redeemer: PoolSellLenderPositionActionWithdrawRedeemer,
    _credential: Credential,
    self: Transaction,
  ) {
    let Transaction {
      inputs,
      outputs,
      reference_inputs,
      redeemers,
      validity_range,
      ..
    } = self
    expect Finite(validFrom) = validity_range.lower_bound.bound_type
    expect Finite(validTo) = validity_range.upper_bound.bound_type
    let config =
      utils.get_config_as_data_list(
        safe_list_at(reference_inputs, redeemer.configRefInputIndex),
        configNFTPolicyId,
        configNFTAssetName,
      )
    let smartTokensSpendScriptHash =
      builtin.un_b_data(utils.safe_list_at(config, 0))
    let poolSpendScriptHash = builtin.un_b_data(utils.safe_list_at(config, 8))
    let poolPolicyId = builtin.un_b_data(utils.safe_list_at(config, 2))
    let loanSpendScriptHash = builtin.un_b_data(utils.safe_list_at(config, 10))
    let loanPolicyId = builtin.un_b_data(utils.safe_list_at(config, 6))
    let lenderBondPolicyId = builtin.un_b_data(utils.safe_list_at(config, 5))
    let poolInputs =
      get_inputs_from_smart_credential(
        inputs,
        Script(poolSpendScriptHash),
        Script(poolPolicyId),
        smartTokensSpendScriptHash,
      )
    let loanRefInputs =
      get_inputs_from_smart_credential(
        reference_inputs,
        Script(loanSpendScriptHash),
        Script(loanPolicyId),
        smartTokensSpendScriptHash,
      )

    //As we loop through the inputs we DO NOT need to ensure that the number of actions is equal to the number of inputs
    utils.indexed_all_with_state(
      poolInputs,
      dict.empty,
      fn(index, poolInput, countedLenderBonds) {
        expect InlineDatum(poolInputDatum) = poolInput.output.datum
        expect poolDatum: PoolDatum = poolInputDatum
        let redeemerAction = safe_list_at(redeemer.actionsForEachInput, index)
        //Avoid DOS attack in case the passed list is empty
        expect list.is_empty(redeemerAction.lenderBondsInfo) == False
        let (lenderBondsValueInPrincipal, newCountedLenderBonds) =
          list.foldr(
            redeemerAction.lenderBondsInfo,
            (0, countedLenderBonds),
            fn(lenderBondInfo, (result, countedLenderBondsDict)) {
              let SellingLenderBondInfo {
                lenderBondInputIndex,
                lenderBondAssetName,
                loanRefInputIndex,
                outputWithLenderTokenIndex,
                poolCollateralIndex,
                collateralOracleRefInputIndex,
                principalOracleRefInputIndex,
              } = lenderBondInfo
              let lenderBondInput = safe_list_at(inputs, lenderBondInputIndex)
              let loanRefInput = safe_list_at(loanRefInputs, loanRefInputIndex)
              let outputWithLenderToken =
                safe_list_at(outputs, outputWithLenderTokenIndex)
              expect InlineDatum(loanRefInputDatum) = loanRefInput.output.datum
              expect loanDatum: LoanDatum = loanRefInputDatum
              expect InlineDatum(outputWithLenderTokenDatum) =
                outputWithLenderToken.datum
              //The value of the loan is the min between the current borrowed principal and the remaining debt
              //as the borrower could have paid in advance some future installments
              let loanValueInPrincipal =
                get_loan_sellable_value(
                  loanDatum.principalAmount,
                  loanDatum.repaidInstallments,
                  loanDatum.totalInstallments,
                  loanDatum.repaymentMode,
                  loanDatum.interestRate,
                  loanDatum.installmentPeriod,
                  loanDatum.initialGracePeriod,
                  validFrom,
                  loanDatum.lendDate,
                )

              let differentLenderBondAddressOrDatumHash =
                !(lenderBondInput.output.address == outputWithLenderToken.address && lenderBondInput.output.datum == outputWithLenderToken.datum)

              expect and {
                  //Avoids attack where fake loans with loanPolicyId as collateral steal the loan nfts
                  loanDatum.collateral.policyId != loanPolicyId,
                  //The loan utxo must back exactly one loan
                  dict.size(
                    assets.tokens(loanRefInput.output.value, loanPolicyId),
                  ) == 1,
                  //Loan utxos can be created by anyone, so the datum must be bounded
                  loanDatum.repaidInstallments >= 0,
                  loanDatum.doneRecasts >= 0,
                  when loanDatum.repaymentMode is {
                    PerpetualLoan { .. } -> True
                    _ ->
                      loanDatum.repaidInstallments < loanDatum.totalInstallments
                  },
                  loanDatum.principalAmount > 0,
                  loanDatum.lendDate <= validTo,
                  //To avoid selling bonds already owned by the pool owner
                  differentLenderBondAddressOrDatumHash,
                  //Lender bond input must have the lender bond
                  quantity_of(
                    lenderBondInput.output.value,
                    lenderBondPolicyId,
                    lenderBondAssetName,
                  ) == 1,
                  //Loan NFT AssetName must be the same of the lender bond
                  quantity_of(
                    loanRefInput.output.value,
                    loanPolicyId,
                    lenderBondAssetName,
                  ) == 1,
                  //Loan must have the same params of this pool and a LTV >= of the one set in this pool
                  is_loan_compatible_with_pool(
                    loanDatum,
                    poolDatum,
                    poolCollateralIndex,
                    rational.round(
                      finance.get_collateral_amount(
                        loanRefInput.output.value,
                        loanDatum.collateral,
                      ),
                    ),
                    collateralOracleRefInputIndex,
                    principalOracleRefInputIndex,
                    validFrom,
                    validTo,
                    reference_inputs,
                    redeemers,
                  ),
                  //The bond output must go to the specified address
                  outputWithLenderToken.address == poolDatum.lenderBondAddress,
                  //The bond output must have the requested InlineDatum
                  crypto.blake2b_256(
                    builtin.serialise_data(outputWithLenderTokenDatum),
                  ) == poolDatum.lenderBondInlineDatumHash,
                  //The bond output must contain the bond
                  quantity_of(
                    outputWithLenderToken.value,
                    lenderBondPolicyId,
                    lenderBondAssetName,
                  ) == 1,
                  //Avoid dossing the bond output
                  length(flatten(outputWithLenderToken.value)) == 2,
                }

              (
                result + loanValueInPrincipal,
                dict.insert_with(
                  countedLenderBondsDict,
                  lenderBondAssetName,
                  True,
                  fn(_, _, _) {
                    fail @"unexpected duplicate key found in dict."
                  },
                ),
              )
            },
          )
        let principalAmount =
          quantity_of(
            poolInput.output.value,
            poolDatum.commonData.principalAsset.policyId,
            poolDatum.commonData.principalAsset.assetName,
          )
        let poolOutput = safe_list_at(outputs, index)
        let principalAmountAfterSelling =
          quantity_of(
            poolOutput.value,
            poolDatum.commonData.principalAsset.policyId,
            poolDatum.commonData.principalAsset.assetName,
          )
        let principalPaid = principalAmount - principalAmountAfterSelling

        and {
          //This prevents a broken pool to extract the pool nft
          poolPolicyId != poolDatum.commonData.principalAsset.policyId,
          quantity_of(
            poolInput.output.value,
            poolPolicyId,
            redeemerAction.poolId,
          ) == 1,
          validity_range_within_an_hour(self),
          //The principal paid from the pool must at max be the total value of the sold bonds
          principalPaid <= lenderBondsValueInPrincipal,
          //The pool must return with the remaining liquidity even if completely emptied.
          validate_output_to_pool(
            poolInput.output.value,
            poolOutput,
            poolDatum,
            poolInput.output.address,
            principalPaid,
          ),
        } |> fn(result) { (result, newCountedLenderBonds) }
      },
    )
  }

  else(_) {
    fail
  }
}

fn validate_output_to_pool(
  inputValue: Value,
  output: Output,
  datum: PoolDatum,
  poolInputAddress: Address,
  principalSpent: Int,
) {
  expect InlineDatum(outputDatum) = output.datum
  let expectedOutputValue =
    add(
      inputValue,
      datum.commonData.principalAsset.policyId,
      datum.commonData.principalAsset.assetName,
      -principalSpent,
    )
  let isDatumCorrect = builtin.equals_data(outputDatum, datum)
  let correctDestination = poolInputAddress == output.address
  and {
    expectedOutputValue == output.value,
    correctDestination,
    isDatumCorrect,
  }
}

fn is_loan_compatible_with_pool(
  loanDatum: LoanDatum,
  poolDatum: PoolDatum,
  collateralIndex: Int,
  loanCollateralAmount: Int,
  collateralOracleRefInputIndex: Int,
  principalOracleRefInputIndex: Int,
  validFrom: Int,
  validTo: Int,
  reference_inputs: List<Input>,
  redeemers: Pairs<ScriptPurpose, Redeemer>,
) {
  //common data
  let cd = poolDatum.commonData
  let poolCollateral =
    safe_list_at(poolDatum.collateralOptions, collateralIndex)
  expect Some(minCollateral) =
    rational.new(
      safe_list_at(poolDatum.minCollateral, collateralIndex),
      safe_list_at(poolDatum.minCollateralDivider, collateralIndex),
    )

  let neededCollateral =
    if poolDatum.dynamicCollateralPrice {
      let collateralOracleRefInput =
        safe_list_at(reference_inputs, collateralOracleRefInputIndex)
      let chosenCollateralOracleToken = poolCollateral.oracleTokenAsset
      expect Some(collateralOraclePriceFeed) =
        retrieve_oracle_data(
          collateralOracleRefInput.output.address.payment_credential,
          collateralOracleRefInput.output.value,
          redeemers,
          validFrom,
          validTo,
          chosenCollateralOracleToken.policyId,
          chosenCollateralOracleToken.assetName,
          poolCollateral.policyId,
          poolCollateral.maybeAssetName,
        )
      let principalOracleRefInput =
        safe_list_at(reference_inputs, principalOracleRefInputIndex)
      expect Some(principalOraclePriceFeed) =
        retrieve_oracle_data(
          principalOracleRefInput.output.address.payment_credential,
          principalOracleRefInput.output.value,
          redeemers,
          validFrom,
          validTo,
          cd.principalOracleAsset.policyId,
          cd.principalOracleAsset.assetName,
          cd.principalAsset.policyId,
          Some(cd.principalAsset.assetName),
        )
      get_needed_collateral_with_oracles(
        loanDatum.principalAmount,
        minCollateral,
        principalOraclePriceFeed,
        collateralOraclePriceFeed,
      )
    } else {
      get_needed_collateral_without_oracles(
        loanDatum.principalAmount,
        minCollateral,
      )
    }
  and {
    //Permissioned pools CANNOT do this action
    poolDatum.permissionedConditionScriptHash == constants.no_permissioned_condition,
    //If the loan has a higher interest rate of the pool, the pool owner is happy to receive more.
    //For Perpetuals, the current interest rate is the one we are interested in, so the loan can
    //be sold even if the original interest rate was lower than the one of the pool.
    when loanDatum.repaymentMode is {
      PerpetualLoan { apyIncreaseLinearCoefficient, .. } -> {
        let timeSinceLendDate = validTo - loanDatum.lendDate
        expect Some(passedHoursSoFarAsRational) =
          rational.new(timeSinceLendDate, 3600000)
        expect Some(apyIncreaseLinearCoefficientAsRational) =
          rational.new(apyIncreaseLinearCoefficient, 1000000)
        expect Some(interestRateAsRational) =
          rational.new(loanDatum.interestRate, 10000)
        expect Some(poolInterestRateAsRational) =
          rational.new(cd.interestRate, 10000)
        //currentAPY = apyIncreaseLinearCoefficient * passedHoursSoFar + interestRate
        let currentLoanPerpetualAPY =
          rational.add(
            rational.mul(
              apyIncreaseLinearCoefficientAsRational,
              passedHoursSoFarAsRational,
            ),
            interestRateAsRational,
          )
        when
          rational.compare(currentLoanPerpetualAPY, poolInterestRateAsRational)
        is {
          Greater -> True
          Equal -> True
          _ -> False
        }
      }
      _ -> loanDatum.interestRate >= cd.interestRate
    },
    loanDatum.totalInstallments == cd.totalInstallments,
    loanDatum.principalAsset == cd.principalAsset,
    loanDatum.principalOracleAsset == cd.principalOracleAsset,
    loanDatum.installmentPeriod == cd.installmentPeriod,
    loanDatum.initialGracePeriod == cd.initialGracePeriod,
    loanDatum.liquidationMode == cd.liquidationMode,
    loanDatum.repaymentMode == cd.repaymentMode,
    loanDatum.repaymentTimeWindow == cd.repaymentTimeWindow,
    loanDatum.penaltyFeeForLateRepayment == cd.penaltyFeeForLateRepayment,
    loanDatum.repaymentReceipts == cd.repaymentReceipts,
    //The pool must support the loan collateral
    poolCollateral == loanDatum.collateral,
    //To have the correct LTV, the collateral in the loan must be >= than the one required by the pool
    loanCollateralAmount >= neededCollateral,
  }
}

fn get_loan_sellable_value(
  principalAmount: Int,
  repaidInstallments: Int,
  totalInstallments: Int,
  repaymentMode: RepaymentMode,
  interestRate: Int,
  installmentPeriod: Int,
  initialGracePeriod: Int,
  valuationTime: Int,
  lendDate: Int,
) {
  when repaymentMode is {
    InterestOnRemainingPrincipal { .. } -> {
      expect Some(principalInEachInstallment) =
        rational.new(principalAmount, totalInstallments)
      expect Some(principalAmountAsRational) = rational.new(principalAmount, 1)
      rational.round(
        rational.sub(
          principalAmountAsRational,
          rational.mul(
            principalInEachInstallment,
            rational.from_int(repaidInstallments),
          ),
        ),
      )
    }
    PrincipalAndInterestOnInstallments -> {
      expect Some(principalInEachInstallment) =
        rational.new(principalAmount, totalInstallments)
      expect Some(principalAmountAsRational) = rational.new(principalAmount, 1)
      rational.round(
        rational.sub(
          principalAmountAsRational,
          rational.mul(
            principalInEachInstallment,
            rational.from_int(repaidInstallments),
          ),
        ),
      )
    }
    PerpetualLoan { apyIncreaseLinearCoefficient, .. } -> {
      expect Some(interestRateAsRational) = rational.new(interestRate, 10000)
      expect and {
          principalAmount >= 0,
          interestRate >= 0,
          apyIncreaseLinearCoefficient >= 0,
          valuationTime >= lendDate,
        }
      min(
        principalAmount,
        get_remaining_debt(
          repaymentMode,
          rational.from_int(principalAmount),
          interestRateAsRational,
          totalInstallments,
          repaidInstallments,
          installmentPeriod,
          initialGracePeriod,
          valuationTime - lendDate,
        ),
      )
    }
  }
}
