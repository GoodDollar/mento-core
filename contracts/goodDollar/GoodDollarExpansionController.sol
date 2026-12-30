// SPDX-License-Identifier: MIT
pragma solidity 0.8.18;

import { IGoodDollarExpansionController } from "contracts/interfaces/IGoodDollarExpansionController.sol";
import { IGoodDollarExchangeProvider } from "contracts/interfaces/IGoodDollarExchangeProvider.sol";
import { IBancorExchangeProvider } from "contracts/interfaces/IBancorExchangeProvider.sol";
import { IERC20 } from "openzeppelin-contracts-next/contracts/token/ERC20/IERC20.sol";
import { IERC20Metadata } from "openzeppelin-contracts-next/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import { IGoodDollar } from "contracts/goodDollar/interfaces/IGoodProtocol.sol";
import { IDistributionHelper } from "contracts/goodDollar/interfaces/IGoodProtocol.sol";

import { OwnableUpgradeable } from "openzeppelin-contracts-upgradeable/contracts/access/OwnableUpgradeable.sol";
import { unwrap, wrap, powu } from "prb/math/UD60x18.sol";

/**
 * @title GoodDollarExpansionController
 * @notice Provides functionality to expand the supply of GoodDollars.
 */
contract GoodDollarExpansionController is IGoodDollarExpansionController, OwnableUpgradeable {
  /* ========================================================= */
  /* ==================== State Variables ==================== */
  /* ========================================================= */

  // EXPANSION_MAX_WEIGHT is the max rate that can be assigned to an exchange
  uint256 public constant EXPANSION_MAX_WEIGHT = 1e18;

  // BANCOR_MAX_WEIGHT is used for BPS calculations in GoodDollarExchangeProvider
  uint32 public constant BANCOR_MAX_WEIGHT = 1e8;

  // Minimum time between interest-based UBI mints for a given exchange
  uint256 public constant INTEREST_MINT_COOLDOWN = 1 days;

  // Denominator for the minimum interest mint threshold (1% of maxInterest)
  uint256 public constant MIN_INTEREST_DIVISOR = 100;

  // Address of the distribution helper contract
  IDistributionHelper public distributionHelper;

  // Address of reserve contract holding the GoodDollar reserve
  address public reserve;

  // Address of the GoodDollar exchange provider
  IGoodDollarExchangeProvider public goodDollarExchangeProvider;

  // Maps exchangeId to exchangeExpansionConfig
  mapping(bytes32 exchangeId => ExchangeExpansionConfig) public exchangeExpansionConfigs;

  // Address of the GoodDollar DAO contract.
  // solhint-disable-next-line var-name-mixedcase
  address public AVATAR;

  /* ===================================================== */
  /* ==================== Constructor ==================== */
  /* ===================================================== */

  /**
   * @dev Should be called with disable=true in deployments when it's accessed through a Proxy.
   * Call this with disable=false during testing, when used without a proxy.
   * @param disable Set to true to run `_disableInitializers()` inherited from
   * openzeppelin-contracts-upgradeable/Initializable.sol
   */
  constructor(bool disable) {
    if (disable) {
      _disableInitializers();
    }
  }

  /// @inheritdoc IGoodDollarExpansionController
  function initialize(
    address _goodDollarExchangeProvider,
    address _distributionHelper,
    address _reserve,
    address _avatar
  ) public initializer {
    __Ownable_init();

    setGoodDollarExchangeProvider(_goodDollarExchangeProvider);
    _setDistributionHelper(_distributionHelper);
    setReserve(_reserve);
    setAvatar(_avatar);
  }

  /* =================================================== */
  /* ==================== Modifiers ==================== */
  /* =================================================== */

  modifier onlyAvatar() {
    require(msg.sender == AVATAR, "Only Avatar can call this function");
    _;
  }

  modifier whenMintFromInterestEnabled() {
    require(isMintFromInterestEnabled, "Mint from interest is disabled");
    _;
  }

  /* ======================================================== */
  /* ==================== View Functions ==================== */
  /* ======================================================== */

  /// @inheritdoc IGoodDollarExpansionController
  function getExpansionConfig(bytes32 exchangeId) public view returns (ExchangeExpansionConfig memory) {
    require(exchangeExpansionConfigs[exchangeId].expansionRate > 0, "Expansion config not set");
    return exchangeExpansionConfigs[exchangeId];
  }

  /* ============================================================ */
  /* ==================== Mutative Functions ==================== */
  /* ============================================================ */

  /// @inheritdoc IGoodDollarExpansionController
  function setGoodDollarExchangeProvider(address _goodDollarExchangeProvider) public onlyOwner {
    require(_goodDollarExchangeProvider != address(0), "GoodDollarExchangeProvider address must be set");
    goodDollarExchangeProvider = IGoodDollarExchangeProvider(_goodDollarExchangeProvider);
    emit GoodDollarExchangeProviderUpdated(_goodDollarExchangeProvider);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function setDistributionHelper(address _distributionHelper) public onlyAvatar {
    return _setDistributionHelper(_distributionHelper);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function setReserve(address _reserve) public onlyOwner {
    require(_reserve != address(0), "Reserve address must be set");
    reserve = _reserve;
    emit ReserveUpdated(_reserve);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function setAvatar(address _avatar) public onlyOwner {
    require(_avatar != address(0), "Avatar address must be set");
    AVATAR = _avatar;
    emit AvatarUpdated(_avatar);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function setExpansionConfig(bytes32 exchangeId, uint64 expansionRate, uint32 expansionFrequency) external onlyAvatar {
    require(expansionRate < EXPANSION_MAX_WEIGHT, "Expansion rate must be less than 100%");
    require(expansionRate > 0, "Expansion rate must be greater than 0");
    require(expansionFrequency > 0, "Expansion frequency must be greater than 0");

    exchangeExpansionConfigs[exchangeId].expansionRate = expansionRate;
    exchangeExpansionConfigs[exchangeId].expansionFrequency = expansionFrequency;

    emit ExpansionConfigSet(exchangeId, expansionRate, expansionFrequency);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function setMintFromInterestEnabled(bool enabled) external onlyAvatar {
    isMintFromInterestEnabled = enabled;
    emit MintFromInterestEnabledUpdated(enabled);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function mintUBIFromInterest(
    bytes32 exchangeId,
    uint256 maxReserveInterestToTransfer
  ) external whenMintFromInterestEnabled returns (uint256 amountMinted) {
    require(maxReserveInterestToTransfer > 0, "Reserve interest must be greater than 0");
    IBancorExchangeProvider.PoolExchange memory exchange = IBancorExchangeProvider(address(goodDollarExchangeProvider))
      .getPoolExchange(exchangeId);

    uint256 precisionMultiplier = 10 ** (18 - IERC20Metadata(exchange.reserveAsset).decimals());
    uint256 maxReserveInterestScaled = maxReserveInterestToTransfer * precisionMultiplier;
    (uint256 cappedInterestScaled, uint256 minInterest) = _capInterestMint(
      exchangeId,
      exchange,
      maxReserveInterestScaled
    );

    uint256 reserveInterestToTransfer = cappedInterestScaled / precisionMultiplier;
    // slither-disable-next-line incorrect-equality
    if (reserveInterestToTransfer == 0) {
      return 0;
    }

    // slither-disable-next-line divide-before-multiply
    uint256 actualInterestScaled = reserveInterestToTransfer * precisionMultiplier;
    require(actualInterestScaled >= minInterest, "Reserve interest below minimum");

    lastInterestMint[exchangeId] = block.timestamp;
    require(
      IERC20(exchange.reserveAsset).transferFrom(msg.sender, reserve, reserveInterestToTransfer),
      "Transfer failed"
    );

    amountMinted = goodDollarExchangeProvider.mintFromInterest(exchangeId, actualInterestScaled);
    require(amountMinted > 0, "Amount minted must be greater than 0");

    IGoodDollar(exchange.tokenAddress).mint(address(distributionHelper), amountMinted);

    // Ignored, because contracts only interacts with trusted contracts and tokens
    // slither-disable-next-line reentrancy-events
    emit InterestUBIMinted(exchangeId, amountMinted);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function mintUBIFromReserveBalance(
    bytes32 exchangeId
  ) external whenMintFromInterestEnabled returns (uint256 amountMinted) {
    IBancorExchangeProvider.PoolExchange memory exchange = IBancorExchangeProvider(address(goodDollarExchangeProvider))
      .getPoolExchange(exchangeId);

    uint256 precisionMultiplier = 10 ** (18 - IERC20Metadata(exchange.reserveAsset).decimals());
    uint256 contractReserveBalance = IERC20(exchange.reserveAsset).balanceOf(reserve) * precisionMultiplier;

    uint256 additionalReserveBalance = contractReserveBalance - exchange.reserveBalance;
    if (additionalReserveBalance > 0) {
      (uint256 cappedInterest, uint256 minInterest) = _capInterestMint(exchangeId, exchange, additionalReserveBalance);
      // Align capped interest to the reserve token's native decimals.
      // slither-disable-next-line divide-before-multiply
      uint256 actualInterestScaled = (cappedInterest / precisionMultiplier) * precisionMultiplier;
      // slither-disable-next-line incorrect-equality
      if (actualInterestScaled == 0) {
        return 0;
      }

      require(actualInterestScaled >= minInterest, "Reserve interest below minimum");

      lastInterestMint[exchangeId] = block.timestamp;
      amountMinted = goodDollarExchangeProvider.mintFromInterest(exchangeId, actualInterestScaled);
      require(amountMinted > 0, "Amount minted must be greater than 0");

      IGoodDollar(exchange.tokenAddress).mint(address(distributionHelper), amountMinted);

      // Ignored, because contracts only interacts with trusted contracts and tokens
      // slither-disable-next-line reentrancy-events
      emit InterestUBIMinted(exchangeId, amountMinted);
    }
  }

  /// @inheritdoc IGoodDollarExpansionController
  function mintUBIFromExpansion(bytes32 exchangeId) external returns (uint256 amountMinted) {
    IBancorExchangeProvider.PoolExchange memory exchange = IBancorExchangeProvider(address(goodDollarExchangeProvider))
      .getPoolExchange(exchangeId);
    ExchangeExpansionConfig memory config = getExpansionConfig(exchangeId);

    bool shouldExpand = block.timestamp >= config.lastExpansion + config.expansionFrequency;
    if (shouldExpand || config.lastExpansion == 0) {
      uint256 reserveRatioScalar = _getReserveRatioScalar(exchangeId);

      amountMinted = goodDollarExchangeProvider.mintFromExpansion(exchangeId, reserveRatioScalar);

      IGoodDollar(exchange.tokenAddress).mint(address(distributionHelper), amountMinted);
      distributionHelper.onDistribution(amountMinted);

      // Ignored, because contracts only interacts with trusted contracts and tokens
      // slither-disable-next-line reentrancy-events
      emit ExpansionUBIMinted(exchangeId, amountMinted);
    }
  }

  /// @inheritdoc IGoodDollarExpansionController
  function mintRewardFromReserveRatio(bytes32 exchangeId, address to, uint256 amount) external onlyAvatar {
    // Defaults to no slippage protection
    mintRewardFromReserveRatio(exchangeId, to, amount, BANCOR_MAX_WEIGHT);
  }

  /// @inheritdoc IGoodDollarExpansionController
  function mintRewardFromReserveRatio(
    bytes32 exchangeId,
    address to,
    uint256 amount,
    uint256 maxSlippagePercentage
  ) public onlyAvatar {
    require(to != address(0), "Recipient address must be set");
    require(amount > 0, "Amount must be greater than 0");
    require(maxSlippagePercentage <= BANCOR_MAX_WEIGHT, "Max slippage percentage cannot be greater than 100%");
    IBancorExchangeProvider.PoolExchange memory exchange = IBancorExchangeProvider(address(goodDollarExchangeProvider))
      .getPoolExchange(exchangeId);

    goodDollarExchangeProvider.updateRatioForReward(exchangeId, amount, maxSlippagePercentage);
    IGoodDollar(exchange.tokenAddress).mint(to, amount);

    // Ignored, because contracts only interacts with trusted contracts and tokens
    // slither-disable-next-line reentrancy-events
    emit RewardMinted(exchangeId, to, amount);
  }

  /* =========================================================== */
  /* ==================== Private Functions ==================== */
  /* =========================================================== */

  /**
   * @notice Sets the distribution helper address.
   * @param _distributionHelper The address of the distribution helper contract.
   */
  function _setDistributionHelper(address _distributionHelper) internal {
    require(_distributionHelper != address(0), "Distribution helper address must be set");
    distributionHelper = IDistributionHelper(_distributionHelper);
    emit DistributionHelperUpdated(_distributionHelper);
  }

  /**
   * @notice Calculates the reserve ratio scalar for the given expansion config.
   * @param exchangeId The ID of the exchange.
   * @return reserveRatioScalar The reserve ratio scalar.
   */
  function _getReserveRatioScalar(bytes32 exchangeId) internal returns (uint256) {
    ExchangeExpansionConfig memory config = getExpansionConfig(exchangeId);
    uint256 numberOfExpansions;

    // If there was no previous expansion, we expand once.
    if (config.lastExpansion == 0) {
      numberOfExpansions = 1;
      exchangeExpansionConfigs[exchangeId].lastExpansion = uint32(block.timestamp);
    } else {
      numberOfExpansions = (block.timestamp - config.lastExpansion) / config.expansionFrequency;
      // slither-disable-next-line divide-before-multiply
      exchangeExpansionConfigs[exchangeId].lastExpansion = uint32(
        config.lastExpansion + numberOfExpansions * config.expansionFrequency
      );
    }

    uint256 stepReserveRatioScalar = EXPANSION_MAX_WEIGHT - config.expansionRate;
    return unwrap(powu(wrap(stepReserveRatioScalar), numberOfExpansions));
  }

  /**
   * @notice Enforces the once-per-day cooldown and computes the cap and minimum for interest mints.
   * @param exchangeId The ID of the exchange.
   * @param exchange The exchange pool configuration.
   * @param reserveInterestScaled The requested interest amount scaled to 18 decimals.
   * @return capped The capped interest amount scaled to 18 decimals.
   * @return minInterest The minimum interest required to consume the daily cooldown (1% of maxInterest).
   */
  function _capInterestMint(
    bytes32 exchangeId,
    IBancorExchangeProvider.PoolExchange memory exchange,
    uint256 reserveInterestScaled
  ) internal view returns (uint256 capped, uint256 minInterest) {
    uint256 maxInterest = (exchange.reserveBalance * exchange.exitContribution) / BANCOR_MAX_WEIGHT;
    // slither-disable-next-line incorrect-equality
    if (maxInterest == 0) {
      return (0, 0);
    }

    uint256 lastMint = lastInterestMint[exchangeId];
    // slither-disable-next-line incorrect-equality
    require(
      lastMint == 0 || block.timestamp >= lastMint + INTEREST_MINT_COOLDOWN,
      "Interest mint cooldown not elapsed"
    );

    capped = reserveInterestScaled > maxInterest ? maxInterest : reserveInterestScaled;
    minInterest = maxInterest / MIN_INTEREST_DIVISOR;
  }

  // Feature flag controlling mintUBIFromInterest and mintUBIFromReserveBalance (defaults to false).
  bool public isMintFromInterestEnabled;

  // Timestamp of the last interest-based UBI mint per exchange.
  mapping(bytes32 exchangeId => uint256) public lastInterestMint;

  /**
   * @dev This empty reserved space is put in place to allow future versions to add new
   * variables without shifting down storage in the inheritance chain.
   * See https://docs.openzeppelin.com/contracts/4.x/upgradeable#storage_gaps
   */
  uint256[49] private __gap;
}
