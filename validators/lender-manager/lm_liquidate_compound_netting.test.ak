//// Cross-lender netting in `lm_liquidate_pay_in_advance_and_compound_action`.
////
//// The proceeds of every liquidated loan are summed per pool, so a loan with a
//// negative contribution would cancel out the proceeds of another lender. The
//// attacker controls their own loan and lender manager datum, and can reach a
//// negative contribution in 3 ways: a huge fee, an equity bigger than the
//// collateral, or an oracle of their own that reports a negative price.
////
//// All 3 attacks below use the same net amount, that was accepted before the fix.

use aiken/builtin
use aiken/interval
use cardano/address.{Address, Script}
use cardano/assets.{Value, add, from_lovelace}
use cardano/transaction.{
  InlineDatum, Input, Output, OutputReference, Transaction, Withdraw,
}
use fluidtokens/types/general.{
  Asset, CardanoWithdrawScript, CollateralAsset, Liquidation,
  PrincipalAndInterestOnInstallments,
}
use fluidtokens/types/lender_manager.{
  LMLiquidatePayInAdvanceAndCompoundWithdrawRedeemer, LenderManagerDatum,
}
use fluidtokens/types/loan.{
  ClaimData, LoanClaimActionWithdrawRedeemer, LoanDatum,
}
use fluidtokens/types/oracle.{Aggregated, CommonFeedData, OracleRedeemer}
use fluidtokens/types/pool.{CommonData, PoolDatum}
use fluidtokens/types/pool_manager.{PoolManagerDatum}
use lender_manager/lm_liquidate_pay_in_advance_and_compound_action

// Every role has a distinct hash, so no filter picks a utxo of another role

const config_nft_policy: ByteArray =
  #"c1000000000000000000000000000000000000000000000000000000"

const config_holder_hash: ByteArray =
  #"c2000000000000000000000000000000000000000000000000000000"

const loan_claim_hash: ByteArray =
  #"c3000000000000000000000000000000000000000000000000000000"

const smart_tokens_spend_hash: ByteArray =
  #"50000000000000000000000000000000000000000000000000000000"

const lender_manager_spend_hash: ByteArray =
  #"1a000000000000000000000000000000000000000000000000000000"

const asset_manager_spend_hash: ByteArray =
  #"a1000000000000000000000000000000000000000000000000000000"

const asset_manager_withdraw_hash: ByteArray =
  #"a2000000000000000000000000000000000000000000000000000000"

const pool_manager_spend_hash: ByteArray =
  #"d1000000000000000000000000000000000000000000000000000000"

const pool_manager_policy: ByteArray =
  #"d2000000000000000000000000000000000000000000000000000000"

const pool_spend_hash: ByteArray =
  #"e1000000000000000000000000000000000000000000000000000000"

const pool_policy: ByteArray =
  #"e2000000000000000000000000000000000000000000000000000000"

const loan_spend_hash: ByteArray =
  #"11000000000000000000000000000000000000000000000000000000"

const loan_policy: ByteArray =
  #"12000000000000000000000000000000000000000000000000000000"

const lender_bond_policy: ByteArray =
  #"b1000000000000000000000000000000000000000000000000000000"

const repayment_policy: ByteArray =
  #"b2000000000000000000000000000000000000000000000000000000"

const victim_oracle_hash: ByteArray =
  #"01000000000000000000000000000000000000000000000000000000"

const attacker_oracle_hash: ByteArray =
  #"02000000000000000000000000000000000000000000000000000000"

const oracle_nft_policy: ByteArray =
  #"03000000000000000000000000000000000000000000000000000000"

const collateral_policy: ByteArray =
  #"f2000000000000000000000000000000000000000000000000000000"

const dummy_hash: ByteArray =
  #"dd000000000000000000000000000000000000000000000000000000"

const config_nft_name: ByteArray = #"434f4e464947"

const collateral_name: ByteArray = #"494147"

const pool_id: ByteArray = #"504f4f4c"

const victim_loan_id: ByteArray = #"01"

const attacker_loan_id: ByteArray = #"02"

const tx_from: Int = 1_800_000_000_000

const tx_to: Int = 1_800_000_600_000

// Numbers of the audit finding: 50,000 IAG at 0.1962 ADA with a 2% fee.
// (50,000 - 2%) * 0.1962 = 9,613.8 ADA
const victim_collateral: Int = 50_000_000_000

const attacker_collateral: Int = 1_000_000

const victim_fee_per_mille: Int = 20

const honest_price: Int = 1_962

const price_denominator: Int = 10_000

/// Minimum compounding fee of ADA pools
const compounding_fee: Int = 1_000_000

/// Each attack contributes -9,612,622,800 lovelace against the 9,613,800,000
/// of the victim, leaving just enough to pay the compounding fee
const netted_liquidity: Int = 1_177_200

type LoanSetup {
  loan_id: ByteArray,
  collateral_amount: Int,
  equity: Int,
  fee_per_mille: Int,
  price: Int,
  oracle_hash: ByteArray,
}

fn victim(equity: Int) -> LoanSetup {
  LoanSetup {
    loan_id: victim_loan_id,
    collateral_amount: victim_collateral,
    equity,
    fee_per_mille: victim_fee_per_mille,
    price: honest_price,
    oracle_hash: victim_oracle_hash,
  }
}

fn attacker(equity: Int, fee_per_mille: Int, price: Int) -> LoanSetup {
  LoanSetup {
    loan_id: attacker_loan_id,
    collateral_amount: attacker_collateral,
    equity,
    fee_per_mille,
    price,
    oracle_hash: attacker_oracle_hash,
  }
}

fn bdata(b: ByteArray) -> Data {
  builtin.b_data(b)
}

/// The action reads slots 0, 2, 5, 6, 7, 8 and 10
fn config_datum() -> Data {
  builtin.constr_data(
    0,
    [
      bdata(smart_tokens_spend_hash),
      bdata(dummy_hash),
      bdata(pool_policy),
      bdata(dummy_hash),
      bdata(dummy_hash),
      bdata(lender_bond_policy),
      bdata(loan_policy),
      bdata(repayment_policy),
      bdata(pool_spend_hash),
      bdata(dummy_hash),
      bdata(loan_spend_hash),
    ],
  )
}

fn script_address(hash: ByteArray) -> Address {
  Address { payment_credential: Script(hash), stake_credential: None }
}

fn out(hash: ByteArray, value: Value, datum: Data) -> Output {
  Output {
    address: script_address(hash),
    value,
    datum: InlineDatum(datum),
    reference_script: None,
  }
}

fn input(index: Int, output: Output) -> Input {
  Input {
    output_reference: OutputReference {
      transaction_id: #"00000000000000000000000000000000000000000000000000000000000000aa",
      output_index: index,
    },
    output,
  }
}

fn ada() -> Asset {
  Asset { policyId: "", assetName: "" }
}

fn liquidation_mode() -> general.LiquidationMode {
  Liquidation {
    lTV: 700,
    lTVDivider: 1000,
    partialLiquidationPenaltyPerMille: 0,
    equityInPrincipalCurrency: False,
  }
}

fn collateral_asset(setup: LoanSetup) -> CollateralAsset {
  CollateralAsset {
    policyId: collateral_policy,
    maybeAssetName: Some(collateral_name),
    oracleTokenAsset: Asset {
      policyId: oracle_nft_policy,
      assetName: setup.loan_id,
    },
  }
}

fn loan_output(setup: LoanSetup) -> Output {
  out(
    loan_spend_hash,
    from_lovelace(2_000_000)
      |> add(collateral_policy, collateral_name, setup.collateral_amount)
      |> add(loan_policy, setup.loan_id, 1),
    LoanDatum {
      doneRecasts: 0,
      principalAmount: 1_000_000,
      lendDate: 1_700_000_000_000,
      repaidInstallments: 0,
      interestRate: 1000,
      totalInstallments: 1,
      principalAsset: ada(),
      principalOracleAsset: ada(),
      installmentPeriod: 720,
      initialGracePeriod: 0,
      liquidationMode: liquidation_mode(),
      repaymentMode: PrincipalAndInterestOnInstallments,
      repaymentTimeWindow: 24,
      penaltyFeeForLateRepayment: 0,
      repaymentReceipts: False,
      originId: "",
      collateral: collateral_asset(setup),
    },
  )
}

fn lender_bond_output(setup: LoanSetup) -> Output {
  out(
    lender_manager_spend_hash,
    from_lovelace(2_000_000) |> add(lender_bond_policy, setup.loan_id, 1),
    LenderManagerDatum {
      lenderAuth: CardanoWithdrawScript { hash: dummy_hash },
      lenderStakeCredential: None,
      shouldLiquidationConvertToPrincipal: True,
      liquidationFeePerMille: setup.fee_per_mille,
      poolId: pool_id,
      principalAsset: ada(),
    },
  )
}

fn oracle_output(setup: LoanSetup) -> Output {
  out(
    setup.oracle_hash,
    from_lovelace(2_000_000) |> add(oracle_nft_policy, setup.loan_id, 1),
    builtin.i_data(0),
  )
}

fn oracle_redeemer(setup: LoanSetup) -> Data {
  let redeemer: Data =
    OracleRedeemer {
      data: Aggregated {
        common: CommonFeedData {
          valid_from: tx_from,
          valid_to: tx_to,
          token: Asset {
            policyId: collateral_policy,
            assetName: collateral_name,
          },
        },
        token_price_in_lovelaces: setup.price,
        token_price_denominator: price_denominator,
      },
      signatures: [],
    }
  redeemer
}

fn claim_data(setup: LoanSetup) -> ClaimData {
  ClaimData {
    liquidationMode: liquidation_mode(),
    lenderBondOutputIndex: 0,
    collateralOracleRefInputIndex: 1,
    principalOracleRefInputIndex: 0,
    lenderAuth: CardanoWithdrawScript { hash: dummy_hash },
    equity: setup.equity,
    loanId: setup.loan_id,
    remainingDebt: 1_100_000,
  }
}

fn pool_output(lovelace: Int) -> Output {
  out(
    pool_spend_hash,
    from_lovelace(lovelace) |> add(pool_policy, pool_id, 1),
    PoolDatum {
      permissionedConditionScriptHash: "NONE",
      extraData: builtin.i_data(0),
      commonData: CommonData {
        principalAsset: ada(),
        principalOracleAsset: ada(),
        interestRate: 1000,
        installmentPeriod: 720,
        totalInstallments: 1,
        initialGracePeriod: 0,
        liquidationMode: liquidation_mode(),
        repaymentMode: PrincipalAndInterestOnInstallments,
        repaymentTimeWindow: 24,
        penaltyFeeForLateRepayment: 0,
        repaymentReceipts: False,
        borrowerBondDestinationScriptHash: "",
      },
      lenderAuth: CardanoWithdrawScript { hash: pool_manager_policy },
      lenderBondAddress: script_address(lender_manager_spend_hash),
      lenderBondInlineDatumHash: "",
      collateralOptions: [],
      minCollateral: [],
      minCollateralDivider: [],
      dynamicCollateralPrice: True,
    },
  )
}

fn pool_manager_output() -> Output {
  out(
    pool_manager_spend_hash,
    from_lovelace(2_000_000) |> add(pool_manager_policy, pool_id, 1),
    PoolManagerDatum {
      poolOwnerAuth: CardanoWithdrawScript { hash: dummy_hash },
      compoudingFeePerMille: 0,
    },
  )
}

/// Liquidates the victim loan together with a second one. `added_liquidity` is
/// what the pool is credited with, before the compounding fee.
fn run(first: LoanSetup, second: LoanSetup, added_liquidity: Int) -> Bool {
  let pool_lovelace = 100_000_000
  let claim_redeemer: Data =
    LoanClaimActionWithdrawRedeemer {
      configRefInputIndex: 0,
      actionsForEachInput: [claim_data(first), claim_data(second)],
    }

  let tx =
    Transaction {
      ..transaction.placeholder,
      inputs: [
        input(0, lender_bond_output(first)),
        input(1, lender_bond_output(second)),
        input(2, loan_output(first)),
        input(3, loan_output(second)),
        input(4, pool_output(pool_lovelace)),
        input(5, pool_manager_output()),
      ],
      reference_inputs: [
        input(
          6,
          out(
            config_holder_hash,
            from_lovelace(2_000_000)
              |> add(config_nft_policy, config_nft_name, 1),
            config_datum(),
          ),
        ),
        input(7, oracle_output(first)),
        input(8, oracle_output(second)),
      ],
      outputs: [
        lender_bond_output(first),
        lender_bond_output(second),
        pool_output(pool_lovelace + added_liquidity - compounding_fee),
        pool_manager_output(),
      ],
      validity_range: interval.between(tx_from, tx_to),
      redeemers: [
        Pair(Withdraw(Script(loan_claim_hash)), claim_redeemer),
        Pair(Withdraw(Script(first.oracle_hash)), oracle_redeemer(first)),
        Pair(Withdraw(Script(second.oracle_hash)), oracle_redeemer(second)),
      ],
    }

  lm_liquidate_pay_in_advance_and_compound_action.actionValidator.withdraw(
    config_nft_policy,
    config_nft_name,
    lender_manager_spend_hash,
    asset_manager_spend_hash,
    asset_manager_withdraw_hash,
    pool_manager_spend_hash,
    pool_manager_policy,
    Script(loan_claim_hash),
    LMLiquidatePayInAdvanceAndCompoundWithdrawRedeemer {
      configRefInputIndex: 0,
      lenderBondInputIndexes: [0, 1],
      lenderBondAssetNames: [first.loan_id, second.loan_id],
      poolIds: [pool_id],
      poolInputIndexes: [0],
      principalAndCollateralOracleRefInputIndexes: [(0, 1), (0, 2)],
    },
    Script(dummy_hash),
    tx,
  )
}

// Accepted: these prove that the rejections below are not caused by the fixture

/// 9,613,800,000 from the first loan + 196,200 from the second one
test two_honest_loans_are_accepted() {
  run(victim(0), attacker(0, 0, honest_price), 9_613_996_200)
}

/// With 10,000 IAG of equity: (40,000 - 2%) * 0.1962 = 7,691.04 ADA
test fee_is_calculated_after_equity() {
  run(victim(10_000_000_000), attacker(0, 0, honest_price), 7_691_236_200)
}

/// Taking the 2% on the entire collateral would give 7,651.8 ADA
test fee_on_entire_collateral_is_rejected() {
  !run(victim(10_000_000_000), attacker(0, 0, honest_price), 7_651_996_200)
}

/// Without negative contributions the pool can't be credited less than due
test underpaying_the_pool_is_rejected() {
  !run(victim(0), attacker(0, 0, honest_price), netted_liquidity)
}

// Attacks

/// The attack described in the audit finding
test netting_with_huge_fee_fails() fail {
  run(victim(0), attacker(0, 48_995_000, honest_price), netted_liquidity)
}

/// Valid fee, but equity bigger than the collateral (negative remaining debt)
test netting_with_equity_above_collateral_fails() fail {
  run(victim(0), attacker(48_995_000_000, 0, honest_price), netted_liquidity)
}

/// Valid fee and positive collateral, but the oracle of the attacker reports a
/// negative price. Only the check after the conversion can stop this one.
test netting_with_negative_oracle_price_fails() fail {
  run(victim(0), attacker(0, 0, -96_126_228), netted_liquidity)
}
