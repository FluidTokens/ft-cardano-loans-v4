use aiken/math.{max, pow}
use aiken/math/rational.{Rational}
use cardano/assets.{Value, ada_policy_id, quantity_of}
use fluidtokens/constants
use fluidtokens/types/general.{
  CollateralAsset, InterestOnRemainingPrincipal, PerpetualLoan,
  PrincipalAndInterestOnInstallments, RepaymentMode,
}
use fluidtokens/types/oracle.{
  Aggregated, Dedicated, OraclePriceFeed, Pooled, PriceDataCharlie,
  PriceDataOrcfax,
}
use fluidtokens/utils.{quantity_of_policy_id}

fn rational_safe_div(r1: rational.Rational, r2: rational.Rational) -> Rational {
  expect Some(result) = rational.div(r1, r2)
  result
}

fn rational_pow(r: rational.Rational, exponent: Int) -> Rational {
  if exponent == 1 {
    r
  } else {
    rational.mul(r, rational_pow(r, exponent - 1))
  }
}

fn get_token_amount_in_lovelace(
  tokenAmount: Rational,
  oraclePriceFeed: OraclePriceFeed,
) -> Rational {
  when oraclePriceFeed is {
    Aggregated { token_price_in_lovelaces, token_price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(token_price_in_lovelaces, token_price_denominator)
      rational.mul(tokenPrice, tokenAmount)
    }
    Pooled { .. } -> fail
    Dedicated { price_in_lovelaces, price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(price_in_lovelaces, price_denominator)
      rational.mul(tokenPrice, tokenAmount)
    }
    PriceDataCharlie { price_in_lovelaces, price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(price_in_lovelaces, price_denominator)
      rational.mul(tokenPrice, tokenAmount)
    }
    PriceDataOrcfax { price_in_lovelaces, price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(price_in_lovelaces, price_denominator)
      rational.mul(tokenPrice, tokenAmount)
    }
  }
}

fn get_lovelace_amount_in_token_currency(
  lovelaces: Rational,
  tokenOraclePriceFeed: OraclePriceFeed,
) -> Rational {
  when tokenOraclePriceFeed is {
    Aggregated { token_price_in_lovelaces, token_price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(token_price_in_lovelaces, token_price_denominator)
      expect Some(tokensAmount) = rational.div(lovelaces, tokenPrice)
      tokensAmount
    }
    Pooled { .. } -> fail
    Dedicated { price_in_lovelaces, price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(price_in_lovelaces, price_denominator)
      expect Some(tokensAmount) = rational.div(lovelaces, tokenPrice)
      tokensAmount
    }
    PriceDataCharlie { price_in_lovelaces, price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(price_in_lovelaces, price_denominator)
      expect Some(tokensAmount) = rational.div(lovelaces, tokenPrice)
      tokensAmount
    }
    PriceDataOrcfax { price_in_lovelaces, price_denominator, .. } -> {
      expect Some(tokenPrice) =
        rational.new(price_in_lovelaces, price_denominator)
      expect Some(tokensAmount) = rational.div(lovelaces, tokenPrice)
      tokensAmount
    }
  }
}

pub fn get_collateral_amount(
  value: Value,
  collateral: CollateralAsset,
) -> Rational {
  rational.from_int(
    if collateral.maybeAssetName == None {
      quantity_of_policy_id(value, collateral.policyId)
    } else {
      expect Some(assetName) = collateral.maybeAssetName
      quantity_of(value, collateral.policyId, assetName)
    },
  )
}

//Formula is: principal * collateralNeededPerPrincipalUnit
//Result is expressed in collateral currency
pub fn get_needed_collateral_without_oracles(
  wantedPrincipalAmount: Int,
  collateralPerSinglePrincipalUnit: Rational,
) {
  let wantedPrincipalAmountAsRational = rational.from_int(wantedPrincipalAmount)
  rational.ceil(
    rational.mul(
      wantedPrincipalAmountAsRational,
      collateralPerSinglePrincipalUnit,
    ),
  )
}

//Formula is: collateral = principal / LTV
//Result is expressed in collateral currency
pub fn get_needed_collateral_with_oracles(
  wantedPrincipalAmount: Int,
  ltv: Rational,
  principalOraclePriceFeed: OraclePriceFeed,
  collateralOraclePriceFeed: OraclePriceFeed,
) -> Int {
  let wantedPrincipalInLovelace =
    get_token_amount_in_lovelace(
      rational.from_int(wantedPrincipalAmount),
      principalOraclePriceFeed,
    )

  expect Some(collateralInLovelace) =
    rational.div(wantedPrincipalInLovelace, ltv)

  rational.ceil(
    get_lovelace_amount_in_token_currency(
      collateralInLovelace,
      collateralOraclePriceFeed,
    ),
  )
}

pub fn get_min_principal_for_collateral_without_oracles(
  collateralAmount: Rational,
  collateralPerSinglePrincipalUnit: Rational,
) {
  expect Some(minPrincipal) =
    rational.div(collateralAmount, collateralPerSinglePrincipalUnit)
  rational.ceil(minPrincipal)
}

pub fn get_min_principal_for_collateral_with_oracles(
  collateralAmount: Rational,
  ltv: Rational,
  principalOraclePriceFeed: OraclePriceFeed,
  collateralOraclePriceFeed: OraclePriceFeed,
) {
  let collateralAmountInLovelace =
    get_token_amount_in_lovelace(collateralAmount, collateralOraclePriceFeed)

  let principalInLovelace = rational.mul(collateralAmountInLovelace, ltv)

  rational.ceil(
    get_lovelace_amount_in_token_currency(
      principalInLovelace,
      principalOraclePriceFeed,
    ),
  )
}

//Liquidate when total debt on collateral is smaller or equal to the decided one
//Total debt is expressed in principal currency and collateral in its own currency
pub fn can_liquidate(
  remainingDebt: Rational,
  collateral: Rational,
  liquidationLtv: Rational,
  principalOraclePriceFeed: OraclePriceFeed,
  collateralOraclePriceFeed: OraclePriceFeed,
) {
  let totalOutstandingDebt =
    get_token_amount_in_lovelace(remainingDebt, principalOraclePriceFeed)
  let collateralInLovelace =
    get_token_amount_in_lovelace(collateral, collateralOraclePriceFeed)

  or {
    collateralInLovelace == rational.zero,
    {
      expect Some(currentLtv) =
        rational.div(totalOutstandingDebt, collateralInLovelace)

      rational.compare(liquidationLtv, currentLtv) == Less
    },
  }
}

//Remaining debt expressed in principal currency
//It ignores any late repayment penalty.
pub fn get_remaining_debt(
  repaymentMode: RepaymentMode,
  principal: Rational,
  interestRate: Rational,
  totalInstallments: Int,
  repaidInstallments: Int,
  installmentPeriod: Int,
  initialGracePeriod: Int,
  timeSinceLendDate: Int,
) {
  when repaymentMode is {
    PerpetualLoan { apyIncreaseLinearCoefficient, .. } -> {
      //The formula is:
      //c = interestRate
      //remainingInterestToPay = principal(hourlyInterestRate*passedHoursSinceLastRepaidInstallment)+principal(m*passedHoursSoFar/8760*passedHoursSoFar)
      //remainingInterestToPay = principal(c/8760*passedHoursSinceLastRepaidInstallment)+principal(m*passedHoursSoFar^2/8760)
      //remainingInterestToPay = principal(c/8760*passedHoursSinceLastRepaidInstallment+m*passedHoursSoFar^2/8760)
      //remainingInterestToPay = principal*(c*passedHoursSinceLastRepaidInstallment+m*passedHoursSoFar^2)/8760
      //remainingDebt = principal + remainingInterestToPay
      expect Some(passedHoursSoFar) = rational.new(timeSinceLendDate, 3600000)
      expect Some(passedHoursSoFarSquared) =
        rational.new(pow(timeSinceLendDate, 2), 12960000000000)
      expect Some(m) = rational.new(apyIncreaseLinearCoefficient, 1000000)

      let accumulatedHoursOfRepaidInstallments =
        rational.from_int(
          if repaidInstallments == 0 {
            0
          } else {
            initialGracePeriod + installmentPeriod * repaidInstallments
          },
        )

      let passedHoursSinceLastRepaidInstallment =
        rational.sub(passedHoursSoFar, accumulatedHoursOfRepaidInstallments)

      let c = interestRate
      let remainingInterestToPay =
        rational_safe_div(
          rational.mul(
            principal,
            rational.add(
              rational.mul(c, passedHoursSinceLastRepaidInstallment),
              rational.mul(m, passedHoursSoFarSquared),
            ),
          ),
          rational.from_int(8760),
        )

      rational.ceil(rational.add(principal, remainingInterestToPay))
    }

    _ ->
      ( totalInstallments - repaidInstallments ) * get_next_installment_amount(
        repaymentMode,
        principal,
        interestRate,
        totalInstallments,
        repaidInstallments,
        installmentPeriod,
        initialGracePeriod,
        False,
        0,
      )
  }
}

//Installment expressed in principal currency
pub fn get_next_installment_amount(
  repaymentMode: RepaymentMode,
  principal: Rational,
  interestRate: Rational,
  totalInstallments: Int,
  repaidInstallments: Int,
  installmentPeriod: Int,
  initialGracePeriod: Int,
  isLate: Bool,
  penaltyFeeForLateRepayment: Int,
) {
  let penaltyFeeAsRational =
    rational.from_int(
      if isLate {
        penaltyFeeForLateRepayment
      } else {
        0
      },
    )
  when repaymentMode is {
    InterestOnRemainingPrincipal { .. } -> {
      let oneAsRational = rational.from_int(1)
      //Amortization formula
      expect Some(interestPerInstallmentAsRational) =
        rational.div(interestRate, rational.from_int(totalInstallments))
      let numerator =
        rational.mul(
          rational.mul(principal, interestPerInstallmentAsRational),
          rational_pow(
            rational.add(oneAsRational, interestPerInstallmentAsRational),
            totalInstallments,
          ),
        )
      let denominator =
        rational.sub(
          rational_pow(
            rational.add(oneAsRational, interestPerInstallmentAsRational),
            totalInstallments,
          ),
          oneAsRational,
        )
      expect Some(result) = rational.div(numerator, denominator)

      rational.ceil(rational.add(result, penaltyFeeAsRational))
    }
    PrincipalAndInterestOnInstallments -> {
      let totalInterest = rational.mul(principal, interestRate)
      expect Some(singleInstallmentAmountAsRational) =
        rational.div(
          rational.add(principal, totalInterest),
          rational.from_int(totalInstallments),
        )
      rational.ceil(
        rational.add(singleInstallmentAmountAsRational, penaltyFeeAsRational),
      )
    }
    PerpetualLoan { .. } -> {
      //Borrower repays only the interest, which corresponds to principal*hourlyInterestRate*periodToPayInHours
      let periodToPayInHours =
        if repaidInstallments == 0 {
          initialGracePeriod + installmentPeriod
        } else {
          installmentPeriod
        }

      expect Some(hourlyInterestRate) =
        rational.div(interestRate, rational.from_int(8760))

      let interestRateInPeriod =
        rational.mul(rational.from_int(periodToPayInHours), hourlyInterestRate)

      //Only pay interest
      let installmentAmount = rational.mul(principal, interestRateInPeriod)

      rational.ceil(rational.add(installmentAmount, penaltyFeeAsRational))
    }
  }
}

//Equity is the value of collateral that should go back to borrower during liquidation, 
//expressed in principal currency
pub fn get_equity(
  collateralAmount: Rational,
  remainingDebt: Rational,
  principalOraclePriceFeed: OraclePriceFeed,
  collateralOraclePriceFeed: OraclePriceFeed,
  partialLiquidationPenaltyPerMille: Int,
) {
  let remainingDebtInLovelace =
    get_token_amount_in_lovelace(remainingDebt, principalOraclePriceFeed)
  let collateralInLovelace =
    get_token_amount_in_lovelace(collateralAmount, collateralOraclePriceFeed)

  expect Some(partialLiquidationPenaltyAsRational) =
    rational.new(partialLiquidationPenaltyPerMille, 1000)

  let partialLiquidationPenalty =
    rational.mul(remainingDebtInLovelace, partialLiquidationPenaltyAsRational)

  let equityInLovelace =
    rational.sub(
      rational.sub(collateralInLovelace, remainingDebtInLovelace),
      partialLiquidationPenalty,
    )

  let equity =
    get_lovelace_amount_in_token_currency(
      equityInLovelace,
      principalOraclePriceFeed,
    )

  rational.floor(equity)
}

pub fn get_equity_in_collateral_currency(
  collateralAmount: Rational,
  remainingDebt: Rational,
  principalOraclePriceFeed: OraclePriceFeed,
  collateralOraclePriceFeed: OraclePriceFeed,
  partialLiquidationPenaltyPerMille: Int,
) {
  let remainingDebtInLovelace =
    get_token_amount_in_lovelace(remainingDebt, principalOraclePriceFeed)
  let collateralInLovelace =
    get_token_amount_in_lovelace(collateralAmount, collateralOraclePriceFeed)

  expect Some(partialLiquidationPenaltyAsRational) =
    rational.new(partialLiquidationPenaltyPerMille, 1000)

  let partialLiquidationPenalty =
    rational.mul(remainingDebtInLovelace, partialLiquidationPenaltyAsRational)

  let equityInLovelace =
    rational.sub(
      rational.sub(collateralInLovelace, remainingDebtInLovelace),
      partialLiquidationPenalty,
    )

  let equity =
    get_lovelace_amount_in_token_currency(
      equityInLovelace,
      collateralOraclePriceFeed,
    )

  rational.floor(equity)
}

pub fn is_repayment_late(
  isPerpetualLoan: Bool,
  currentTime: Int,
  lendDate: Int,
  initialGracePeriod: Int,
  repaidInstallments: Int,
  installmentPeriod: Int,
  repaymentTimeWindow: Int,
) {
  let periodToLatestPaidInstallment =
    ( repaidInstallments + 1 ) * installmentPeriod
  and {
    !(isPerpetualLoan && installmentPeriod == 0),
    currentTime > lendDate + (
      initialGracePeriod + periodToLatestPaidInstallment + repaymentTimeWindow
    ) * constants.hour_to_millis,
  }
}

pub fn convertFromAToBWithOracles(
  aOraclePriceFeed: OraclePriceFeed,
  bOraclePriceFeed: OraclePriceFeed,
  aAmount: Rational,
) {
  let aAmountInLovelace =
    get_token_amount_in_lovelace(aAmount, aOraclePriceFeed)

  rational.ceil(
    get_lovelace_amount_in_token_currency(aAmountInLovelace, bOraclePriceFeed),
  )
}

//Collateral that the lender receives from a liquidation, expressed in collateral currency.
//The bot fee is calculated on what is left after the borrower equity, so with a fee
//between 0 and 1000 per mille it can never exceed the proceeds of the loan.
pub fn get_liquidation_proceeds(
  collateralAmount: Int,
  equity: Int,
  liquidationFeePerMille: Int,
) -> Int {
  expect liquidationFeePerMille >= 0
  expect liquidationFeePerMille <= 1000
  let recoverableCollateral = collateralAmount - equity
  //Equity can be bigger than the collateral when the remaining debt is negative
  expect recoverableCollateral >= 0
  recoverableCollateral - recoverableCollateral * liquidationFeePerMille / 1000
}

//Fee the compounding bot keeps from the liquidity added to a pool.
//ADA pools always pay at least min_compounding_fee_lovelace, even with 0 per mille.
//Token pools need no floor: the bot already keeps the min-ADA of each compounded utxo.
pub fn get_compounding_fee(
  addedLiquidity: Int,
  compoudingFeePerMille: Int,
  principalPolicyId: ByteArray,
) -> Int {
  expect compoudingFeePerMille >= 0
  let perMilleFee = addedLiquidity * compoudingFeePerMille / 1000
  if principalPolicyId == ada_policy_id {
    max(perMilleFee, constants.min_compounding_fee_lovelace)
  } else {
    perMilleFee
  }
}

test compounding_fee_zero_per_mille_ada_pays_floor() {
  get_compounding_fee(50_000_000, 0, ada_policy_id) == 1_000_000
}

test compounding_fee_per_mille_above_floor() {
  get_compounding_fee(500_000_000, 5, ada_policy_id) == 2_500_000
}

test compounding_fee_token_pool_has_no_floor() {
  get_compounding_fee(50_000_000, 0, #"aa") == 0
}

test compounding_fee_negative_per_mille_fails() fail {
  get_compounding_fee(50_000_000, -1, ada_policy_id) == 0
}

test liquidation_proceeds_without_equity() {
  get_liquidation_proceeds(100_000_000, 0, 10) == 99_000_000
}

test liquidation_proceeds_fee_is_calculated_after_equity() {
  get_liquidation_proceeds(1_000, 900, 200) == 80
}

test liquidation_proceeds_max_fee_leaves_zero() {
  get_liquidation_proceeds(1_000, 900, 1000) == 0
}

test liquidation_proceeds_equity_equal_to_collateral() {
  get_liquidation_proceeds(1_000, 1_000, 20) == 0
}

test liquidation_proceeds_fee_above_1000_fails() fail {
  get_liquidation_proceeds(1_000, 0, 1001) <= 0
}

test liquidation_proceeds_negative_fee_fails() fail {
  get_liquidation_proceeds(1_000, 0, -1) >= 0
}

test liquidation_proceeds_equity_above_collateral_fails() fail {
  get_liquidation_proceeds(1_000, 1_001, 20) <= 0
}
