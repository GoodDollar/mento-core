// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity 0.8.18;

import { Test, console2 } from "forge-std/Test.sol";
import { Broker } from "contracts/swap/Broker.sol";
import { GoodDollarExchangeProvider } from "contracts/goodDollar/GoodDollarExchangeProvider.sol";
import { IBancorExchangeProvider } from "contracts/interfaces/IBancorExchangeProvider.sol";
import { ITradingLimits } from "contracts/interfaces/ITradingLimits.sol";
import { MockReserve } from "test/utils/mocks/MockReserve.sol";
import { TestERC20 } from "test/utils/mocks/TestERC20.sol";
import { USDC } from "test/utils/mocks/USDC.sol";

/// @notice Unprivileged caller used to exercise swap paths against local Broker + GoodDollarExchangeProvider.
contract LocalReserveStepsTrader {
  Broker public immutable BROKER;
  GoodDollarExchangeProvider public immutable PROVIDER;
  bytes32 public immutable EXCHANGE_ID;
  USDC public immutable USDC_TOKEN;
  TestERC20 public immutable GD_TOKEN;

  constructor(Broker _broker, GoodDollarExchangeProvider _provider, bytes32 _exchangeId, USDC _usdc, TestERC20 _gd) {
    BROKER = _broker;
    PROVIDER = _provider;
    EXCHANGE_ID = _exchangeId;
    USDC_TOKEN = _usdc;
    GD_TOKEN = _gd;
    _usdc.approve(address(_broker), type(uint256).max);
    _gd.approve(address(_broker), type(uint256).max);
  }

  function buy(uint256 x) external returns (uint256) {
    return BROKER.swapIn(address(PROVIDER), EXCHANGE_ID, address(USDC_TOKEN), address(GD_TOKEN), x, 0);
  }

  function sell(uint256 x) external returns (uint256) {
    return BROKER.swapIn(address(PROVIDER), EXCHANGE_ID, address(GD_TOKEN), address(USDC_TOKEN), x, 0);
  }

  /// @notice Executes `n` sales of `amount` wei of G$.
  function sellMany(uint256 n, uint256 amount) external {
    for (uint256 i; i < n; i++) {
      BROKER.swapIn(address(PROVIDER), EXCHANGE_ID, address(GD_TOKEN), address(USDC_TOKEN), amount, 0);
    }
  }

  /// @notice Executes `n` sales of 10 to 19 wei of G$ (original dust-sell exploit vector).
  function tiny(uint256 n) external {
    for (uint256 i; i < n; i++) {
      IBancorExchangeProvider.PoolExchange memory p = PROVIDER.getPoolExchange(EXCHANGE_ID);
      uint256 best;
      uint256 amount = 10;
      for (uint256 k = 10; k < 20; k++) {
        uint256 f = mulmod(p.tokenSupply - (k - 1), p.reserveRatio, 1e8);
        if (f > best) {
          best = f;
          amount = k;
        }
      }
      BROKER.swapIn(address(PROVIDER), EXCHANGE_ID, address(GD_TOKEN), address(USDC_TOKEN), amount, 0);
    }
  }
}

/**
 * @title ReserveStepsBugTest
 * @notice Regression tests verifying that the BancorExchangeProvider exit-contribution
 *         ratio step-down bug and TradingLimits sub-unit netflow inflation/DoS bugs are fixed.
 */
contract ReserveStepsBugTest is Test {
  uint256 constant INITIAL_RESERVE_USDC = 183_837_827_428; // ~183,837.83 USDC (6 decimals)
  uint256 constant INITIAL_GD_SUPPLY = 3_888_242_874 * 1e18;
  uint32 constant INITIAL_RATIO = 38_294_569;
  uint32 constant EXIT_CONTRIBUTION = 10_000_000; // 10%
  uint256 constant LOW = 1_500_000;

  Broker broker;
  GoodDollarExchangeProvider provider;
  MockReserve reserve;
  USDC usdc;
  TestERC20 gd;
  bytes32 exchangeId;
  LocalReserveStepsTrader t;

  address avatar = makeAddr("avatar");
  address expansionController = makeAddr("expansionController");

  function setUp() public {
    usdc = new USDC("USD Coin", "USDC");
    gd = new TestERC20("GoodDollar", "G$");
    reserve = new MockReserve();
    reserve.addCollateralAsset(address(usdc));
    reserve.addToken(address(gd));

    provider = new GoodDollarExchangeProvider(false);
    broker = new Broker(true);

    address[] memory exchangeProviders = new address[](1);
    exchangeProviders[0] = address(provider);
    address[] memory reserves = new address[](1);
    reserves[0] = address(reserve);
    broker.initialize(exchangeProviders, reserves);

    provider.initialize(address(broker), address(reserve), expansionController, avatar);

    IBancorExchangeProvider.PoolExchange memory pool = IBancorExchangeProvider.PoolExchange({
      reserveAsset: address(usdc),
      tokenAddress: address(gd),
      tokenSupply: INITIAL_GD_SUPPLY,
      reserveBalance: INITIAL_RESERVE_USDC,
      reserveRatio: INITIAL_RATIO,
      exitContribution: EXIT_CONTRIBUTION
    });

    vm.prank(avatar);
    exchangeId = provider.createExchange(pool);

    ITradingLimits.Config memory limits = ITradingLimits.Config({
      timestep0: 7 days,
      timestep1: 30 days,
      limit0In: type(int48).max - 1,
      limit0Out: 20_000,
      limit1In: type(int48).max,
      limit1Out: 50_000,
      limitGlobal: 0,
      flags: 0x03 // L0 | L1
    });
    broker.configureTradingLimit(exchangeId, address(usdc), limits);

    usdc.mint(address(reserve), INITIAL_RESERVE_USDC);

    t = new LocalReserveStepsTrader(broker, provider, exchangeId, usdc, gd);
    usdc.mint(address(t), 20_000e6);
  }

  function ratio() internal view returns (uint256) {
    return provider.getPoolExchange(exchangeId).reserveRatio;
  }

  function net() internal view returns (int48 a, int48 b) {
    (, , a, b, ) = broker.tradingLimitsState(exchangeId ^ bytes32(uint256(uint160(address(usdc)))));
  }

  function subflow() internal view returns (int64 a, int64 b) {
    (a, b, ) = broker.tradingLimitsSubflow(exchangeId ^ bytes32(uint256(uint160(address(usdc)))));
  }

  /// 1. Original 10-19 wei tiny-sell exploit vector reverts because amountOut rounds to 0
  function test_1_tiny_sales_revert_on_zero_amountOut() public {
    t.buy(20_000e6);
    uint256 r = ratio();
    vm.expectRevert("amountOut must be greater than 0");
    t.tiny(1);
    assertEq(ratio(), r);
  }

  /// 2. Minimum valid sales on the 6-decimal pool keep reserveRatio monotonic and do not inflate remaining holdings
  ///    (direct 1-wei exitContribution step-down regression is in BancorExchangeProvider.t.sol)
  function test_2_small_valid_sales_preserve_monotonic_ratio() public {
    t.buy(20_000e6);
    uint256 minValidSell = broker.getAmountIn(address(provider), exchangeId, address(gd), address(usdc), 2);
    uint256 x = gd.balanceOf(address(t)) - (minValidSell * 200);
    uint256 s = vm.snapshotState();
    uint256 plain = t.sell(x);
    vm.revertToState(s);

    uint256 r = ratio();
    t.sellMany(200, minValidSell);
    assertGe(ratio(), r);

    uint256 after_ = t.sell(x);
    assertLe(after_, plain);
  }

  /// 3. Across 200 random ratio points between LOW and hi, minimum valid sales keep reserveRatio monotonic
  function test_3_sample_points_valid_sales_preserve_ratio() public {
    t.buy(20_000e6);
    uint256 hi = ratio();
    uint256 s = vm.snapshotState();
    uint256 rnd = 7;
    for (uint256 i; i < 200; i++) {
      rnd = uint256(keccak256(abi.encode(rnd)));
      uint256 r = LOW + (rnd % (hi - LOW));
      setRatio(uint32(r));
      uint256 minValidSell = broker.getAmountIn(address(provider), exchangeId, address(gd), address(usdc), 2);
      t.sellMany(5, minValidSell);
      assertGe(ratio(), r);
      vm.revertToState(s);
    }
  }

  /// 4. control: the same purchase and sale without manipulation loses money
  function test_4_control_round_trip() public {
    t.buy(20_000e6);
    t.sell(gd.balanceOf(address(t)));
    console2.log("end without tiny sales", usdc.balanceOf(address(t)));
    assertLt(usdc.balanceOf(address(t)), 20_000e6);
  }

  /// 5. 1-wei USDC buys no longer inflate whole-unit netflow and cannot bypass the 7-day outflow limit
  function test_5_tiny_buys_cannot_bypass_outflow_limit() public {
    uint256 got = t.buy(20_000e6 - 5000);
    setRatio(uint32(LOW));

    (int48 netBefore, ) = net();
    (int64 subBefore, ) = subflow();
    for (uint256 i; i < 1000; i++) {
      t.buy(1);
    }
    (int48 netAfter, ) = net();
    (int64 subAfter, ) = subflow();

    // 1000 x 1 raw USDC = 0.001 USDC: netflow stays unchanged, subflow increases by exactly 1000
    assertEq(netAfter - netBefore, 0);
    assertEq(subAfter - subBefore, 1000);

    // 7-day outflow limit still blocks draining the reserve
    vm.expectRevert("L0Out Exceeded");
    t.sell(got);
  }

  /// 6. Small 1-raw-USDC sells no longer burn whole-unit outflow limits (prevents cheap outflow DoS)
  function test_6_tiny_sells_cannot_dos_outflow_limit() public {
    t.buy(100e6);

    (int48 netBefore, ) = net();
    (int64 subBefore, ) = subflow();
    for (uint256 i; i < 100; i++) {
      vm.prank(address(t));
      broker.swapOut(address(provider), exchangeId, address(gd), address(usdc), 1, type(uint256).max);
    }
    (int48 netAfter, ) = net();
    (int64 subAfter, ) = subflow();

    // Selling 100 x 1 raw USDC = 0.0001 USDC decrements total flow by exactly 100 raw units (not 100 whole USDC)
    int256 totalBefore = int256(netBefore) * 1e6 + int256(subBefore);
    int256 totalAfter = int256(netAfter) * 1e6 + int256(subAfter);
    assertEq(totalBefore - totalAfter, 100);
    assertEq(netAfter, 99);
    assertEq(subAfter, 999_900);
  }

  function setRatio(uint32 r) internal {
    uint256 old = ratio();
    vm.record();
    provider.getPoolExchange(exchangeId);
    (bytes32[] memory rd, ) = vm.accesses(address(provider));
    for (uint256 i; i < rd.length; i++) {
      uint256 v = uint256(vm.load(address(provider), rd[i]));
      if (uint32(v) == old && uint32(v >> 32) == EXIT_CONTRIBUTION) {
        vm.store(address(provider), rd[i], bytes32(((v >> 32) << 32) | r));
        assertEq(ratio(), r);
        return;
      }
    }
    revert("ratio slot not found");
  }
}
