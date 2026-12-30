// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity 0.8.18;
// solhint-disable func-name-mixedcase, var-name-mixedcase, state-visibility
// solhint-disable const-name-snakecase, max-states-count, contract-name-camelcase

import { Test } from "forge-std/Test.sol";
import { ERC20Mock } from "openzeppelin-contracts-next/contracts/mocks/ERC20Mock.sol";
import { ERC20DecimalsMock } from "openzeppelin-contracts-next/contracts/mocks/ERC20DecimalsMock.sol";
import { GoodDollarExpansionController } from "contracts/goodDollar/GoodDollarExpansionController.sol";
import { GoodDollarExchangeProvider } from "contracts/goodDollar/GoodDollarExchangeProvider.sol";

import { IGoodDollarExpansionController } from "contracts/interfaces/IGoodDollarExpansionController.sol";
import { IGoodDollarExchangeProvider } from "contracts/interfaces/IGoodDollarExchangeProvider.sol";
import { IBancorExchangeProvider } from "contracts/interfaces/IBancorExchangeProvider.sol";
import { IDistributionHelper } from "contracts/goodDollar/interfaces/IGoodProtocol.sol";
import { IReserve } from "contracts/interfaces/IReserve.sol";

import { GoodDollarExpansionControllerHarness } from "test/utils/harnesses/GoodDollarExpansionControllerHarness.sol";

contract GoodDollarExpansionControllerTest is Test {
  /* ------- Events from IGoodDollarExpansionController ------- */

  event GoodDollarExchangeProviderUpdated(address indexed exchangeProvider);

  event DistributionHelperUpdated(address indexed distributionHelper);

  event ReserveUpdated(address indexed reserve);

  event AvatarUpdated(address indexed avatar);

  event ExpansionConfigSet(bytes32 indexed exchangeId, uint64 expansionRate, uint32 expansionFrequency);

  event RewardMinted(bytes32 indexed exchangeId, address indexed to, uint256 amount);

  event InterestUBIMinted(bytes32 indexed exchangeId, uint256 amount);

  event ExpansionUBIMinted(bytes32 indexed exchangeId, uint256 amount);

  event MintFromInterestEnabledUpdated(bool enabled);

  /* ------------------------------------------- */

  ERC20Mock public reserveToken;
  ERC20Mock public token;

  address public exchangeProvider;
  address public distributionHelper;
  address public reserveAddress;
  address public avatarAddress;
  address public registryAddress;

  bytes32 exchangeId = "ExchangeId";

  uint64 expansionRate = 1e18 * 0.01;
  uint32 expansionFrequency = uint32(1 days);

  IBancorExchangeProvider.PoolExchange pool;

  function setUp() public virtual {
    reserveToken = new ERC20Mock("cUSD", "cUSD", address(this), 1);
    token = new ERC20Mock("Good$", "G$", address(this), 1);

    exchangeProvider = makeAddr("ExchangeProvider");
    distributionHelper = makeAddr("DistributionHelper");
    reserveAddress = makeAddr("Reserve");
    avatarAddress = makeAddr("Avatar");
    registryAddress = makeAddr("Registry");

    deployCodeTo("Registry", abi.encode(true), registryAddress);
    deployCodeTo("Reserve", abi.encode(true), reserveAddress);

    pool = IBancorExchangeProvider.PoolExchange({
      reserveAsset: address(reserveToken),
      tokenAddress: address(token),
      tokenSupply: 7 * 1e9 * 1e18,
      reserveBalance: 200_000 * 1e18,
      reserveRatio: 0.2 * 1e8, // 20%
      exitContribution: 0.1 * 1e8 // 10%
    });

    vm.mockCall(
      exchangeProvider,
      abi.encodeWithSelector(IBancorExchangeProvider(exchangeProvider).getPoolExchange.selector),
      abi.encode(pool)
    );
    IReserve(reserveAddress).setRegistry(registryAddress);
  }

  function initializeGoodDollarExpansionController() internal returns (GoodDollarExpansionController) {
    GoodDollarExpansionController expansionController = new GoodDollarExpansionController(false);

    expansionController.initialize(exchangeProvider, distributionHelper, reserveAddress, avatarAddress);

    return expansionController;
  }
}

contract GoodDollarExpansionControllerTest_initializerSettersGetters is GoodDollarExpansionControllerTest {
  GoodDollarExpansionController expansionController;

  function setUp() public override {
    super.setUp();
    expansionController = initializeGoodDollarExpansionController();
  }

  /* ---------- Initilizer ---------- */

  function test_initializer() public view {
    assertEq(address(expansionController.distributionHelper()), distributionHelper);
    assertEq(expansionController.reserve(), reserveAddress);
    assertEq(address(expansionController.goodDollarExchangeProvider()), exchangeProvider);
    assertEq(expansionController.AVATAR(), avatarAddress);
    assertFalse(expansionController.isMintFromInterestEnabled());
  }

  /* ---------- Getters ---------- */

  function test_getExpansionConfig_whenConfigIsNotSet_shouldRevert() public {
    vm.expectRevert("Expansion config not set");
    expansionController.getExpansionConfig("NotSetExchangeId");
  }

  function test_getExpansionConfig_whenConfigIsSet_shouldReturnConfig() public {
    vm.prank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);

    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );

    assertEq(config.expansionRate, expansionRate);
    assertEq(config.expansionFrequency, expansionFrequency);
    assertEq(config.lastExpansion, 0);
  }

  /* ---------- Setters ---------- */

  function test_setGoodDollarExchangeProvider_whenSenderIsNotOwner_shouldRevert() public {
    vm.prank(makeAddr("NotOwner"));
    vm.expectRevert("Ownable: caller is not the owner");
    expansionController.setGoodDollarExchangeProvider(makeAddr("NewExchangeProvider"));
  }

  function test_setGoodDollarExchangeProvider_whenAddressIsZero_shouldRevert() public {
    vm.expectRevert("GoodDollarExchangeProvider address must be set");
    expansionController.setGoodDollarExchangeProvider(address(0));
  }

  function test_setGoodDollarExchangeProvider_whenSenderIsOwner_shouldUpdateAndEmit() public {
    address newExchangeProvider = makeAddr("NewExchangeProvider");
    vm.expectEmit(true, true, true, true);
    emit GoodDollarExchangeProviderUpdated(newExchangeProvider);
    expansionController.setGoodDollarExchangeProvider(newExchangeProvider);

    assertEq(address(expansionController.goodDollarExchangeProvider()), newExchangeProvider);
  }

  function test_setDistributionHelper_whenCallerIsNotAvatar_shouldRevert() public {
    vm.prank(makeAddr("NotAvatar"));
    vm.expectRevert("Only Avatar can call this function");
    expansionController.setDistributionHelper(makeAddr("NewDistributionHelper"));
  }

  function test_setDistributionHelper_whenCallerIsOwner_shouldRevert() public {
    vm.expectRevert("Only Avatar can call this function");
    expansionController.setDistributionHelper(makeAddr("NewDistributionHelper"));
  }

  function test_setDistributionHelper_whenAddressIsZero_shouldRevert() public {
    vm.startPrank(avatarAddress);
    vm.expectRevert("Distribution helper address must be set");
    expansionController.setDistributionHelper(address(0));
    vm.stopPrank();
  }

  function test_setDistributionHelper_whenCallerIsAvatar_shouldUpdateAndEmit() public {
    vm.startPrank(avatarAddress);
    address newDistributionHelper = makeAddr("NewDistributionHelper");
    vm.expectEmit(true, true, true, true);
    emit DistributionHelperUpdated(newDistributionHelper);
    expansionController.setDistributionHelper(newDistributionHelper);

    assertEq(address(expansionController.distributionHelper()), newDistributionHelper);
    vm.stopPrank();
  }

  function test_setReserve_whenSenderIsNotOwner_shouldRevert() public {
    vm.prank(makeAddr("NotOwner"));
    vm.expectRevert("Ownable: caller is not the owner");
    expansionController.setReserve(makeAddr("NewReserve"));
  }

  function test_setReserve_whenAddressIsZero_shouldRevert() public {
    vm.expectRevert("Reserve address must be set");
    expansionController.setReserve(address(0));
  }

  function test_setReserve_whenCallerIsOwner_shouldUpdateAndEmit() public {
    address newReserve = makeAddr("NewReserve");
    vm.expectEmit(true, true, true, true);
    emit ReserveUpdated(newReserve);
    expansionController.setReserve(newReserve);

    assertEq(expansionController.reserve(), newReserve);
  }

  function test_setAvatar_whenSenderIsNotOwner_shouldRevert() public {
    vm.prank(makeAddr("NotOwner"));
    vm.expectRevert("Ownable: caller is not the owner");
    expansionController.setAvatar(makeAddr("NewAvatar"));
  }

  function test_setAvatar_whenAddressIsZero_shouldRevert() public {
    vm.expectRevert("Avatar address must be set");
    expansionController.setAvatar(address(0));
  }

  function test_setAvatar_whenCallerIsOwner_shouldUpdateAndEmit() public {
    address newAvatar = makeAddr("NewAvatar");
    vm.expectEmit(true, true, true, true);
    emit AvatarUpdated(newAvatar);
    expansionController.setAvatar(newAvatar);

    assertEq(expansionController.AVATAR(), newAvatar);
  }

  function test_setExpansionConfig_whenSenderIsNotAvatar_shouldRevert() public {
    vm.prank(makeAddr("NotAvatar"));
    vm.expectRevert("Only Avatar can call this function");
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
  }

  function test_setExpansionConfig_whenExpansionRateIsLargerOrEqualToOne_shouldRevert() public {
    expansionRate = 1e18;

    vm.prank(avatarAddress);
    vm.expectRevert("Expansion rate must be less than 100%");
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
  }

  function test_setExpansionConfig_whenExpansionRateIsZero_shouldRevert() public {
    expansionRate = 0;

    vm.prank(avatarAddress);
    vm.expectRevert("Expansion rate must be greater than 0");
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
  }

  function test_setExpansionConfig_whenExpansionFrequencyIsZero_shouldRevert() public {
    expansionFrequency = 0;

    vm.prank(avatarAddress);
    vm.expectRevert("Expansion frequency must be greater than 0");
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
  }

  function test_setExpansionConfig_whenCallerIsAvatar_shouldUpdateAndEmit() public {
    vm.prank(avatarAddress);
    vm.expectEmit(true, true, true, true);
    emit ExpansionConfigSet(exchangeId, expansionRate, expansionFrequency);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);

    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );

    assertEq(config.expansionRate, expansionRate);
    assertEq(config.expansionFrequency, expansionFrequency);
    assertEq(config.lastExpansion, 0);
  }

  function test_setMintFromInterestEnabled_whenCallerIsNotAvatar_shouldRevert() public {
    vm.prank(makeAddr("NotAvatar"));
    vm.expectRevert("Only Avatar can call this function");
    expansionController.setMintFromInterestEnabled(true);
  }

  function test_setMintFromInterestEnabled_whenCallerIsOwner_shouldRevert() public {
    vm.expectRevert("Only Avatar can call this function");
    expansionController.setMintFromInterestEnabled(true);
  }

  function test_setMintFromInterestEnabled_whenCallerIsAvatar_shouldUpdateAndEmit() public {
    vm.startPrank(avatarAddress);
    vm.expectEmit(true, true, true, true);
    emit MintFromInterestEnabledUpdated(true);
    expansionController.setMintFromInterestEnabled(true);
    assertTrue(expansionController.isMintFromInterestEnabled());

    vm.expectEmit(true, true, true, true);
    emit MintFromInterestEnabledUpdated(false);
    expansionController.setMintFromInterestEnabled(false);
    assertFalse(expansionController.isMintFromInterestEnabled());
    vm.stopPrank();
  }
}

contract GoodDollarExpansionControllerTest_mintUBIFromInterest is GoodDollarExpansionControllerTest {
  GoodDollarExpansionController expansionController;

  function setUp() public override {
    super.setUp();
    expansionController = initializeGoodDollarExpansionController();
    vm.startPrank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
    expansionController.setMintFromInterestEnabled(true);
    vm.stopPrank();

    vm.mockCall(
      exchangeProvider,
      abi.encodeWithSelector(IGoodDollarExchangeProvider(exchangeProvider).mintFromInterest.selector),
      abi.encode(1000e18)
    );
  }

  function test_mintUBIFromInterest_whenDisabled_shouldRevert() public {
    vm.prank(avatarAddress);
    expansionController.setMintFromInterestEnabled(false);
    vm.expectRevert("Mint from interest is disabled");
    expansionController.mintUBIFromInterest(exchangeId, 1000e18);
  }

  function test_mintUBIFromInterest_whenReserveInterestIs0_shouldRevert() public {
    vm.expectRevert("Reserve interest must be greater than 0");
    expansionController.mintUBIFromInterest(exchangeId, 0);
  }

  function test_mintUBIFromInterest_whenAmountToMintIsLargerThan0_shouldMintTransferAndEmit() public {
    uint256 reserveInterest = 1000e18;
    uint256 amountToMint = 1000e18;
    address interestCollector = makeAddr("InterestCollector");

    deal(address(reserveToken), interestCollector, reserveInterest);
    assertEq(reserveToken.balanceOf(interestCollector), reserveInterest);

    uint256 interestCollectorBalanceBefore = reserveToken.balanceOf(interestCollector);
    uint256 reserveBalanceBefore = reserveToken.balanceOf(reserveAddress);
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.startPrank(interestCollector);
    reserveToken.approve(address(expansionController), reserveInterest);

    vm.expectEmit(true, true, true, true);
    emit InterestUBIMinted(exchangeId, amountToMint);
    expansionController.mintUBIFromInterest(exchangeId, reserveInterest);

    assertEq(reserveToken.balanceOf(reserveAddress), reserveBalanceBefore + reserveInterest);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
    assertEq(reserveToken.balanceOf(interestCollector), interestCollectorBalanceBefore - reserveInterest);
  }
}

contract GoodDollarExpansionControllerTest_mintUBIFromReserveBalance is GoodDollarExpansionControllerTest {
  GoodDollarExpansionController expansionController;

  function setUp() public override {
    super.setUp();
    expansionController = initializeGoodDollarExpansionController();
    vm.startPrank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
    expansionController.setMintFromInterestEnabled(true);
    vm.stopPrank();

    vm.mockCall(
      exchangeProvider,
      abi.encodeWithSelector(IGoodDollarExchangeProvider(exchangeProvider).mintFromInterest.selector),
      abi.encode(1000e18)
    );
  }

  function test_mintUBIFromReserveBalance_whenDisabled_shouldRevert() public {
    vm.prank(avatarAddress);
    expansionController.setMintFromInterestEnabled(false);
    vm.expectRevert("Mint from interest is disabled");
    expansionController.mintUBIFromReserveBalance(exchangeId);
  }

  function test_mintUBIFromReserveBalance_whenAdditionalReserveBalanceIs0_shouldReturn0() public {
    deal(address(reserveToken), reserveAddress, pool.reserveBalance);
    uint256 amountMinted = expansionController.mintUBIFromReserveBalance(exchangeId);
    assertEq(amountMinted, 0);
  }

  function test_mintUBIFromReserveBalance_whenReserveAssetDecimalsIsLessThan18_shouldScaleCorrectly() public {
    ERC20DecimalsMock reserveToken6DecimalsMock = new ERC20DecimalsMock("Reserve Token", "RES", 6);
    IBancorExchangeProvider.PoolExchange memory pool2 = IBancorExchangeProvider.PoolExchange({
      reserveAsset: address(reserveToken6DecimalsMock),
      tokenAddress: address(token),
      tokenSupply: 7 * 1e9 * 1e18,
      reserveBalance: 200_000 * 1e18, // internally scaled to 18 decimals
      reserveRatio: 0.2 * 1e8, // 20%
      exitContribution: 0.1 * 1e8 // 10%
    });

    uint256 reserveInterest = 1000e6;
    deal(address(reserveToken6DecimalsMock), reserveAddress, 200_000 * 1e6 + reserveInterest);

    vm.mockCall(
      address(exchangeProvider),
      abi.encodeWithSelector(IBancorExchangeProvider(exchangeProvider).getPoolExchange.selector, exchangeId),
      abi.encode(pool2)
    );

    vm.expectCall(
      address(exchangeProvider),
      abi.encodeWithSelector(
        IGoodDollarExchangeProvider(exchangeProvider).mintFromInterest.selector,
        exchangeId,
        reserveInterest * 1e12
      )
    );
    expansionController.mintUBIFromReserveBalance(exchangeId);
  }

  function test_mintUBIFromReserveBalance_whenAdditionalReserveBalanceIsLargerThan0_shouldMintAndEmit() public {
    uint256 amountToMint = 1000e18;
    uint256 additionalReserveBalance = 1000e18;

    deal(address(reserveToken), reserveAddress, pool.reserveBalance + additionalReserveBalance);

    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectEmit(true, true, true, true);
    emit InterestUBIMinted(exchangeId, amountToMint);
    uint256 amountMinted = expansionController.mintUBIFromReserveBalance(exchangeId);

    assertEq(amountMinted, amountToMint);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
  }
}

contract GoodDollarExpansionControllerTest_mintUBIFromExpansion is GoodDollarExpansionControllerTest {
  GoodDollarExpansionController expansionController;

  function setUp() public override {
    super.setUp();
    expansionController = initializeGoodDollarExpansionController();
    vm.prank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);

    vm.mockCall(
      exchangeProvider,
      abi.encodeWithSelector(IGoodDollarExchangeProvider(exchangeProvider).mintFromExpansion.selector),
      abi.encode(1000e18)
    );

    vm.mockCall(
      distributionHelper,
      abi.encodeWithSelector(IDistributionHelper(distributionHelper).onDistribution.selector),
      abi.encode(true)
    );
  }

  function test_mintUBIFromExpansion_whenExpansionConfigIsNotSet_shouldRevert() public {
    vm.expectRevert("Expansion config not set");
    expansionController.mintUBIFromExpansion("NotSetExchangeId");
  }

  function test_mintUBIFromExpansion_whenLessThanExpansionFrequencyPassed_shouldNotExpand() public {
    // doing one initial expansion to not be first expansion
    // since on first expansion the expansion is always applied once.
    expansionController.mintUBIFromExpansion(exchangeId);

    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );
    skip(config.expansionFrequency - 1);

    assertEq(expansionController.mintUBIFromExpansion(exchangeId), 0);
  }

  function test_mintUBIFromExpansion_whenFirstExpansionAndLessThanExpansionFrequencyPassed_shouldExpand1Time() public {
    // 1 day has passed since last expansion and expansion rate is 1% so the rate passed to the exchangeProvider
    // should be 0.99^1 = 0.99
    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );
    assert(block.timestamp < config.lastExpansion + config.expansionFrequency);
    uint256 reserveRatioScalar = 1e18 * 0.99;
    uint256 amountToMint = 1000e18;
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectEmit(true, true, true, true);
    emit ExpansionUBIMinted(exchangeId, amountToMint);

    vm.expectCall(
      exchangeProvider,
      abi.encodeWithSelector(
        IGoodDollarExchangeProvider(exchangeProvider).mintFromExpansion.selector,
        exchangeId,
        reserveRatioScalar
      )
    );
    vm.expectCall(
      distributionHelper,
      abi.encodeWithSelector(IDistributionHelper(distributionHelper).onDistribution.selector, amountToMint)
    );

    uint256 amountMinted = expansionController.mintUBIFromExpansion(exchangeId);
    config = expansionController.getExpansionConfig(exchangeId);

    assertEq(amountMinted, amountToMint);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
    assertEq(config.lastExpansion, block.timestamp);
  }

  function test_mintUBIFromExpansion_whenFirstExpansionAndMultipleExpansionFrequenciesPassed_shouldExpand1Time()
    public
  {
    // 1 day has passed since last expansion and expansion rate is 1% so the rate passed to the exchangeProvider
    // should be 0.99^1 = 0.99
    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );
    skip(config.expansionFrequency * 3 + 1);
    assert(block.timestamp > config.lastExpansion + config.expansionFrequency * 3);
    uint256 reserveRatioScalar = 1e18 * 0.99;
    uint256 amountToMint = 1000e18;
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectEmit(true, true, true, true);
    emit ExpansionUBIMinted(exchangeId, amountToMint);

    vm.expectCall(
      exchangeProvider,
      abi.encodeWithSelector(
        IGoodDollarExchangeProvider(exchangeProvider).mintFromExpansion.selector,
        exchangeId,
        reserveRatioScalar
      )
    );
    vm.expectCall(
      distributionHelper,
      abi.encodeWithSelector(IDistributionHelper(distributionHelper).onDistribution.selector, amountToMint)
    );

    uint256 amountMinted = expansionController.mintUBIFromExpansion(exchangeId);
    config = expansionController.getExpansionConfig(exchangeId);

    assertEq(amountMinted, amountToMint);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
    assertEq(config.lastExpansion, block.timestamp);
  }

  function test_mintUBIFromExpansion_when1DayPassed_shouldCalculateCorrectRateAndExpand() public {
    // doing one initial expansion to not be first expansion
    // since on first expansion the expansion is always applied once.
    expansionController.mintUBIFromExpansion(exchangeId);

    // 1 day has passed since last expansion and expansion rate is 1% so the rate passed to the exchangeProvider
    // should be 0.99^1 = 0.99
    uint256 reserveRatioScalar = 1e18 * 0.99;
    skip(expansionFrequency);

    uint256 amountToMint = 1000e18;
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectCall(
      exchangeProvider,
      abi.encodeWithSelector(
        IGoodDollarExchangeProvider(exchangeProvider).mintFromExpansion.selector,
        exchangeId,
        reserveRatioScalar
      )
    );
    vm.expectCall(
      distributionHelper,
      abi.encodeWithSelector(IDistributionHelper(distributionHelper).onDistribution.selector, amountToMint)
    );

    vm.expectEmit(true, true, true, true);
    emit ExpansionUBIMinted(exchangeId, amountToMint);

    uint256 amountMinted = expansionController.mintUBIFromExpansion(exchangeId);
    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );

    assertEq(amountMinted, amountToMint);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
    assertEq(config.lastExpansion, block.timestamp);
  }

  function test_mintUBIFromExpansion_whenThreeAndAHalfDaysPassed_shouldMintCorrectAmountAndSetLastExpansion() public {
    // doing one initial expansion to not be first expansion
    // since on first expansion the expansion is always applied once.
    expansionController.mintUBIFromExpansion(exchangeId);

    // 3 days have passed since last expansion and expansion rate is 1% so the rate passed to the exchangeProvider
    // should be 0.99^3 = 0.970299
    uint256 reserveRatioScalar = 1e18 * 0.970299;

    IGoodDollarExpansionController.ExchangeExpansionConfig memory stateBefore = expansionController.getExpansionConfig(
      exchangeId
    );

    // 3.5 days have passed since last expansion
    skip((7 * expansionFrequency) / 2);

    uint256 amountToMint = 1000e18;
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectEmit(true, true, true, true);
    emit ExpansionUBIMinted(exchangeId, amountToMint);

    vm.expectCall(
      exchangeProvider,
      abi.encodeWithSelector(
        IGoodDollarExchangeProvider(exchangeProvider).mintFromExpansion.selector,
        exchangeId,
        reserveRatioScalar
      )
    );
    vm.expectCall(
      distributionHelper,
      abi.encodeWithSelector(IDistributionHelper(distributionHelper).onDistribution.selector, amountToMint)
    );

    uint256 amountMinted = expansionController.mintUBIFromExpansion(exchangeId);
    IGoodDollarExpansionController.ExchangeExpansionConfig memory config = expansionController.getExpansionConfig(
      exchangeId
    );

    assertEq(amountMinted, amountToMint);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
    assertEq(config.lastExpansion, stateBefore.lastExpansion + expansionFrequency * 3);
  }
}

contract GoodDollarExpansionControllerTest_getExpansionScalar is GoodDollarExpansionControllerTest {
  GoodDollarExpansionControllerHarness expansionController;

  function setUp() public override {
    super.setUp();
    expansionController = new GoodDollarExpansionControllerHarness(false);
    expansionController.initialize(exchangeProvider, distributionHelper, reserveAddress, avatarAddress);
  }

  function test_getExpansionScaler_whenStepReserveRatioScalerIs1_shouldReturn1() public {
    vm.prank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, 1e18 - 1, 1);
    // stepReserveRatioScalar is 1e18 - expansionRate = 1e18 - (1e18 - 1) = 1
    assertEq(expansionController.exposed_getReserveRatioScalar(exchangeId), 1);
  }

  function testFuzz_getExpansionScaler(
    uint256 _expansionRate,
    uint256 _expansionFrequency,
    uint256 _lastExpansion,
    uint256 _timeDelta
  ) public {
    uint64 expansionRate = uint64(bound(_expansionRate, 1, 1e18 - 1));
    uint32 expansionFrequency = uint32(bound(_expansionFrequency, 1, 1e6));
    uint32 lastExpansion = uint32(bound(_lastExpansion, 0, 1e6));
    uint32 timeDelta = uint32(bound(_timeDelta, 0, 1e6));

    skip(lastExpansion + timeDelta);

    vm.prank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);
    expansionController.setLastExpansion(exchangeId, lastExpansion);
    uint256 scaler = expansionController.exposed_getReserveRatioScalar(exchangeId);

    assert(scaler >= 0 && scaler <= 1e18);
  }
}

contract GoodDollarExpansionControllerTest_mintRewardFromReserveRatio is GoodDollarExpansionControllerTest {
  GoodDollarExpansionController expansionController;

  function setUp() public override {
    super.setUp();
    expansionController = initializeGoodDollarExpansionController();
    vm.prank(avatarAddress);
    expansionController.setExpansionConfig(exchangeId, expansionRate, expansionFrequency);

    vm.mockCall(
      exchangeProvider,
      abi.encodeWithSelector(IGoodDollarExchangeProvider(exchangeProvider).updateRatioForReward.selector),
      abi.encode(true)
    );
  }

  function test_mintRewardFromReserveRatio_whenCallerIsNotAvatar_shouldRevert() public {
    vm.prank(makeAddr("NotAvatar"));
    vm.expectRevert("Only Avatar can call this function");
    expansionController.mintRewardFromReserveRatio(exchangeId, makeAddr("To"), 1000e18);
  }

  function test_mintRewardFromReserveRatio_whenToIsZero_shouldRevert() public {
    vm.prank(avatarAddress);
    vm.expectRevert("Recipient address must be set");
    expansionController.mintRewardFromReserveRatio(exchangeId, address(0), 1000e18);
  }

  function test_mintRewardFromReserveRatio_whenAmountIs0_shouldRevert() public {
    vm.prank(avatarAddress);
    vm.expectRevert("Amount must be greater than 0");
    expansionController.mintRewardFromReserveRatio(exchangeId, makeAddr("To"), 0);
  }

  function test_mintRewardFromReserveRatio_whenSlippageIsGreaterThan100_shouldRevert() public {
    vm.prank(avatarAddress);
    vm.expectRevert("Max slippage percentage cannot be greater than 100%");
    expansionController.mintRewardFromReserveRatio(exchangeId, makeAddr("To"), 1000e18, 1e8 + 1);
  }

  function test_mintRewardFromReserveRatio_whenCallerIsAvatar_shouldMintAndEmit() public {
    uint256 amountToMint = 1000e18;
    address to = makeAddr("To");
    uint256 toBalanceBefore = token.balanceOf(to);

    vm.expectEmit(true, true, true, true);
    emit RewardMinted(exchangeId, to, amountToMint);

    vm.prank(avatarAddress);
    expansionController.mintRewardFromReserveRatio(exchangeId, to, amountToMint);

    assertEq(token.balanceOf(to), toBalanceBefore + amountToMint);
  }

  function test_mintRewardFromReserveRatio_whenCustomSlippage_shouldMintAndEmit() public {
    uint256 amountToMint = 1000e18;
    address to = makeAddr("To");
    uint256 toBalanceBefore = token.balanceOf(to);

    vm.expectEmit(true, true, true, true);
    emit RewardMinted(exchangeId, to, amountToMint);

    vm.prank(avatarAddress);
    expansionController.mintRewardFromReserveRatio(exchangeId, to, amountToMint, 1);

    assertEq(token.balanceOf(to), toBalanceBefore + amountToMint);
  }
}

contract GoodDollarExpansionControllerIntegrationTest is GoodDollarExpansionControllerTest {
  address brokerAddress = makeAddr("Broker");
  GoodDollarExpansionController _expansionController;
  GoodDollarExchangeProvider _exchangeProvider;
  ERC20DecimalsMock reserveToken6DecimalsMock;

  function setUp() public override {
    super.setUp();
    _exchangeProvider = new GoodDollarExchangeProvider(false);
    _expansionController = new GoodDollarExpansionController(false);

    _expansionController.initialize(address(_exchangeProvider), distributionHelper, reserveAddress, avatarAddress);
    _exchangeProvider.initialize(brokerAddress, reserveAddress, address(_expansionController), avatarAddress);

    reserveToken6DecimalsMock = new ERC20DecimalsMock("Reserve Token", "RES", 6);
    IBancorExchangeProvider.PoolExchange memory poolExchange = IBancorExchangeProvider.PoolExchange({
      reserveAsset: address(reserveToken6DecimalsMock),
      tokenAddress: address(token),
      tokenSupply: 7 * 1e9 * 1e18,
      reserveBalance: 200_000 * 1e6,
      reserveRatio: 0.2 * 1e8, // 20%
      exitContribution: 0.1 * 1e8 // 10%
    });

    vm.mockCall(
      reserveAddress,
      abi.encodeWithSelector(IReserve(reserveAddress).isStableAsset.selector, address(token)),
      abi.encode(true)
    );
    vm.mockCall(
      reserveAddress,
      abi.encodeWithSelector(IReserve(reserveAddress).isCollateralAsset.selector, address(reserveToken6DecimalsMock)),
      abi.encode(true)
    );
    vm.startPrank(avatarAddress);
    exchangeId = _exchangeProvider.createExchange(poolExchange);
    _expansionController.setMintFromInterestEnabled(true);
    vm.stopPrank();
  }

  function test_mintUBIFromReserveBalance_whenReserveTokenHas6Decimals_shouldMintAndEmit() public {
    uint256 reserveInterest = 1000e6;
    // amountToMint = reserveInterest * tokenSupply / reserveBalance
    uint256 amountToMint = 35_000_000e18;

    deal(address(reserveToken6DecimalsMock), reserveAddress, 200_000 * 1e6 + reserveInterest);
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectEmit(true, true, true, true);
    emit InterestUBIMinted(exchangeId, amountToMint);
    uint256 amountMinted = _expansionController.mintUBIFromReserveBalance(exchangeId);

    assertEq(amountMinted, amountToMint);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
  }

  function test_mintUBIFromInterest_whenReserveTokenHas6Decimals_shouldMintAndEmit() public {
    uint256 reserveInterest = 1000e6;
    // amountToMint = reserveInterest * tokenSupply / reserveBalance
    uint256 amountToMint = 35_000_000e18;
    address interestCollector = makeAddr("InterestCollector");

    deal(address(reserveToken6DecimalsMock), interestCollector, reserveInterest);

    vm.startPrank(interestCollector);
    reserveToken6DecimalsMock.approve(address(_expansionController), reserveInterest);

    uint256 interestCollectorBalanceBefore = reserveToken6DecimalsMock.balanceOf(interestCollector);
    uint256 reserveBalanceBefore = reserveToken6DecimalsMock.balanceOf(reserveAddress);
    uint256 distributionHelperBalanceBefore = token.balanceOf(distributionHelper);

    vm.expectEmit(true, true, true, true);
    emit InterestUBIMinted(exchangeId, amountToMint);
    uint256 amountMinted = _expansionController.mintUBIFromInterest(exchangeId, reserveInterest);

    assertEq(amountMinted, amountToMint);

    assertEq(reserveToken6DecimalsMock.balanceOf(reserveAddress), reserveBalanceBefore + reserveInterest);
    assertEq(token.balanceOf(distributionHelper), distributionHelperBalanceBefore + amountToMint);
    assertEq(reserveToken6DecimalsMock.balanceOf(interestCollector), interestCollectorBalanceBefore - reserveInterest);
  }

  uint256 internal poolCounter;

  function _create18DecimalPool(uint32 reserveRatio, uint32 exitContribution) internal returns (bytes32 poolId) {
    string memory sym = string(abi.encodePacked("GS$", vm.toString(poolCounter++)));
    ERC20Mock token18 = new ERC20Mock("Good$ Sandwich", sym, address(this), 0);
    IBancorExchangeProvider.PoolExchange memory poolConfig = IBancorExchangeProvider.PoolExchange({
      reserveAsset: address(reserveToken),
      tokenAddress: address(token18),
      tokenSupply: 1_000e18,
      reserveBalance: 1_000e18,
      reserveRatio: reserveRatio,
      exitContribution: exitContribution
    });

    vm.mockCall(
      reserveAddress,
      abi.encodeWithSelector(IReserve(reserveAddress).isStableAsset.selector, address(token18)),
      abi.encode(true)
    );
    vm.mockCall(
      reserveAddress,
      abi.encodeWithSelector(IReserve(reserveAddress).isCollateralAsset.selector, address(reserveToken)),
      abi.encode(true)
    );

    vm.prank(avatarAddress);
    poolId = _exchangeProvider.createExchange(poolConfig);
    return poolId;
  }

  function test_mintUBIFromReserveBalance_whenExitContributionIsZero_mintsZeroAndPreventsSandwich() public {
    bytes32 poolId = _create18DecimalPool(0.2 * 1e8, 0);
    IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);

    uint256 interest = 100e18;
    uint256 tradeIn = 10_000e18;

    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + interest);

    vm.prank(brokerAddress);
    uint256 tokensBought = _exchangeProvider.swapIn(poolId, address(reserveToken), poolBefore.tokenAddress, tradeIn);
    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + interest + tradeIn);

    // With exitContribution == 0, amount is capped to 0 and cooldown is not consumed.
    uint256 actualMinted = _expansionController.mintUBIFromReserveBalance(poolId);
    assertEq(actualMinted, 0);
    assertEq(_expansionController.lastInterestMint(poolId), 0);

    vm.prank(brokerAddress);
    uint256 reserveOut = _exchangeProvider.swapIn(poolId, poolBefore.tokenAddress, address(reserveToken), tokensBought);
    assertLe(reserveOut, tradeIn);
  }

  function test_mintUBIFromReserveBalance_sandwichWithExitContribution_stillReducesUBI() public {
    bytes32 poolId = _create18DecimalPool(0.2 * 1e8, 0.1 * 1e8);
    IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);

    uint256 interest = 100e18;
    uint256 tradeIn = 10_000e18;
    uint256 honestMinted = (interest * poolBefore.tokenSupply) / poolBefore.reserveBalance; // 100e18

    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + interest);

    vm.prank(brokerAddress);
    uint256 tokensBought = _exchangeProvider.swapIn(poolId, address(reserveToken), poolBefore.tokenAddress, tradeIn);
    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + interest + tradeIn);

    uint256 actualMinted = _expansionController.mintUBIFromReserveBalance(poolId);

    vm.prank(brokerAddress);
    uint256 reserveOut = _exchangeProvider.swapIn(poolId, poolBefore.tokenAddress, address(reserveToken), tokensBought);

    // With 10% exit contribution and I = 10% of R0, the round-trip is unprofitable.
    assertLt(reserveOut, tradeIn);

    // Yet UBI minted to distributionHelper is still reduced by ~85.3%.
    assertLt(actualMinted, honestMinted);
    assertApproxEqRel(actualMinted, 14.69e18, 0.01e18);
  }

  function test_mintUBIFromInterest_whenExitContributionIsZero_mintsZeroAndPreventsSandwich() public {
    bytes32 poolId = _create18DecimalPool(0.2 * 1e8, 0);
    IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);

    uint256 interest = 100e18;
    uint256 tradeIn = 10_000e18;

    address interestDepositor = makeAddr("InterestDepositor");
    deal(address(reserveToken), interestDepositor, interest);
    vm.prank(interestDepositor);
    reserveToken.approve(address(_expansionController), interest);

    vm.prank(brokerAddress);
    uint256 tokensBought = _exchangeProvider.swapIn(poolId, address(reserveToken), poolBefore.tokenAddress, tradeIn);

    // With exitContribution == 0, transfer is capped to 0, nothing is minted, and cooldown is not consumed.
    vm.prank(interestDepositor);
    uint256 actualMinted = _expansionController.mintUBIFromInterest(poolId, interest);
    assertEq(actualMinted, 0);
    assertEq(reserveToken.balanceOf(interestDepositor), interest);
    assertEq(_expansionController.lastInterestMint(poolId), 0);

    vm.prank(brokerAddress);
    uint256 reserveOut = _exchangeProvider.swapIn(poolId, poolBefore.tokenAddress, address(reserveToken), tokensBought);
    assertLe(reserveOut, tradeIn);
  }

  function test_interestMint_cooldownEnforcedOncePerDay() public {
    bytes32 poolId = _create18DecimalPool(0.2 * 1e8, 0.1 * 1e8);
    IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);
    uint256 maxInterest = (poolBefore.reserveBalance * uint256(0.1 * 1e8)) / 1e8; // 100e18
    uint256 minInterest = maxInterest / 100; // 1e18
    uint256 interest = 10e18;

    address depositor = makeAddr("Depositor");
    deal(address(reserveToken), depositor, interest * 3);
    vm.prank(depositor);
    reserveToken.approve(address(_expansionController), interest * 3);

    // Small calls below minimum revert and do NOT consume the cooldown.
    vm.prank(depositor);
    vm.expectRevert("Reserve interest below minimum");
    _expansionController.mintUBIFromInterest(poolId, minInterest - 1);
    assertEq(_expansionController.lastInterestMint(poolId), 0);

    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + minInterest - 1);
    vm.expectRevert("Reserve interest below minimum");
    _expansionController.mintUBIFromReserveBalance(poolId);
    assertEq(_expansionController.lastInterestMint(poolId), 0);

    // First valid mint succeeds even at initial timestamp < 1 days.
    vm.prank(depositor);
    _expansionController.mintUBIFromInterest(poolId, interest);
    assertEq(_expansionController.lastInterestMint(poolId), block.timestamp);

    // Second mint within 1 day reverts for both mintUBIFromInterest and mintUBIFromReserveBalance.
    vm.prank(depositor);
    vm.expectRevert("Interest mint cooldown not elapsed");
    _expansionController.mintUBIFromInterest(poolId, interest);

    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + interest * 2);
    vm.expectRevert("Interest mint cooldown not elapsed");
    _expansionController.mintUBIFromReserveBalance(poolId);

    // Just before 1 day still reverts.
    skip(1 days - 1);
    vm.prank(depositor);
    vm.expectRevert("Interest mint cooldown not elapsed");
    _expansionController.mintUBIFromInterest(poolId, interest);

    // At exactly 1 day, mint succeeds again.
    skip(1);
    vm.prank(depositor);
    _expansionController.mintUBIFromInterest(poolId, interest);
    assertEq(_expansionController.lastInterestMint(poolId), block.timestamp);
  }

  function test_interestMint_whenExitContributionSetToZeroDuringCooldown_returnsZero() public {
    bytes32 poolId = _create18DecimalPool(0.2 * 1e8, 0.1 * 1e8);
    IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);
    uint256 interest = 10e18;

    address depositor = makeAddr("Depositor");
    deal(address(reserveToken), depositor, interest * 2);
    vm.prank(depositor);
    reserveToken.approve(address(_expansionController), interest * 2);

    // First mint succeeds and starts the cooldown.
    vm.prank(depositor);
    uint256 firstMinted = _expansionController.mintUBIFromInterest(poolId, interest);
    assertGt(firstMinted, 0);
    uint256 firstTimestamp = block.timestamp;
    assertEq(_expansionController.lastInterestMint(poolId), firstTimestamp);

    // Avatar sets exitContribution to 0 during the active cooldown.
    vm.prank(avatarAddress);
    _exchangeProvider.setExitContribution(poolId, 0);

    // Both paths return 0 instead of reverting on cooldown, without transferring or updating lastInterestMint.
    vm.prank(depositor);
    assertEq(_expansionController.mintUBIFromInterest(poolId, interest), 0);
    assertEq(reserveToken.balanceOf(depositor), interest);
    assertEq(_expansionController.lastInterestMint(poolId), firstTimestamp);

    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + interest * 2);
    assertEq(_expansionController.mintUBIFromReserveBalance(poolId), 0);
    assertEq(_expansionController.lastInterestMint(poolId), firstTimestamp);
  }

  function test_interestCap_acrossExitContributionsAndReserveRatios() public {
    uint32[4] memory reserveRatios = [
      uint32(0.1 * 1e8),
      uint32(0.2 * 1e8),
      uint32(0.28571428 * 1e8),
      uint32(0.5 * 1e8)
    ];
    uint32[4] memory exitContributions = [uint32(0), uint32(0.01 * 1e8), uint32(0.05 * 1e8), uint32(0.1 * 1e8)];

    for (uint256 i = 0; i < reserveRatios.length; i++) {
      for (uint256 j = 0; j < exitContributions.length; j++) {
        uint32 ratio = reserveRatios[i];
        uint32 exitContribution = exitContributions[j];
        bytes32 poolId = _create18DecimalPool(ratio, exitContribution);
        IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);
        uint256 maxInterest = (poolBefore.reserveBalance * exitContribution) / 1e8;

        // Passing maxInterest + 1 caps the transferred and minted amount to maxInterest.
        address depositor = makeAddr("Depositor");
        deal(address(reserveToken), depositor, maxInterest + 1);
        vm.prank(depositor);
        reserveToken.approve(address(_expansionController), maxInterest + 1);

        vm.prank(depositor);
        uint256 minted = _expansionController.mintUBIFromInterest(poolId, maxInterest + 1);

        // Only maxInterest is transferred from depositor; 1 wei remains.
        assertEq(reserveToken.balanceOf(depositor), 1);

        if (exitContribution == 0) {
          assertEq(minted, 0);
          assertEq(_expansionController.lastInterestMint(poolId), 0);
        } else {
          assertGt(minted, 0);
          assertEq(_expansionController.lastInterestMint(poolId), block.timestamp);
          assertEq(_exchangeProvider.getPoolExchange(poolId).reserveBalance, poolBefore.reserveBalance + maxInterest);
        }
      }
    }
  }

  function test_mintUBIFromReserveBalance_capsExcessReserveBalance() public {
    bytes32 poolId = _create18DecimalPool(0.2 * 1e8, 0.05 * 1e8);
    IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);
    uint256 maxInterest = (poolBefore.reserveBalance * uint256(0.05 * 1e8)) / 1e8; // 50e18
    uint256 excess = 200e18;

    deal(address(reserveToken), reserveAddress, poolBefore.reserveBalance + maxInterest + excess);

    uint256 minted = _expansionController.mintUBIFromReserveBalance(poolId);
    uint256 expectedMinted = (maxInterest * poolBefore.tokenSupply) / poolBefore.reserveBalance;

    assertEq(minted, expectedMinted);
    assertEq(_exchangeProvider.getPoolExchange(poolId).reserveBalance, poolBefore.reserveBalance + maxInterest);
    assertEq(_expansionController.lastInterestMint(poolId), block.timestamp);
  }

  function test_interestCap_preventsProfitableSandwichAtMaxAllowed() public {
    uint32[3] memory reserveRatios = [uint32(0.1 * 1e8), uint32(0.2 * 1e8), uint32(0.5 * 1e8)];
    uint32[3] memory exitContributions = [uint32(0.01 * 1e8), uint32(0.05 * 1e8), uint32(0.1 * 1e8)];

    for (uint256 i = 0; i < reserveRatios.length; i++) {
      for (uint256 j = 0; j < exitContributions.length; j++) {
        bytes32 poolId = _create18DecimalPool(reserveRatios[i], exitContributions[j]);
        IBancorExchangeProvider.PoolExchange memory poolBefore = _exchangeProvider.getPoolExchange(poolId);
        uint256 maxInterest = (poolBefore.reserveBalance * exitContributions[j]) / 1e8;
        uint256 tradeIn = 10_000e18;

        address depositor = makeAddr("Depositor");
        deal(address(reserveToken), depositor, maxInterest);
        vm.prank(depositor);
        reserveToken.approve(address(_expansionController), maxInterest);

        vm.prank(brokerAddress);
        uint256 tokensBought = _exchangeProvider.swapIn(
          poolId,
          address(reserveToken),
          poolBefore.tokenAddress,
          tradeIn
        );

        vm.prank(depositor);
        _expansionController.mintUBIFromInterest(poolId, maxInterest);

        vm.prank(brokerAddress);
        uint256 reserveOut = _exchangeProvider.swapIn(
          poolId,
          poolBefore.tokenAddress,
          address(reserveToken),
          tokensBought
        );

        assertLt(reserveOut, tradeIn);
      }
    }
  }
}
