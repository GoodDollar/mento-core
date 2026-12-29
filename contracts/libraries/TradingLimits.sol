// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity 0.8.18;
pragma experimental ABIEncoderV2;

import { ITradingLimits } from "contracts/interfaces/ITradingLimits.sol";

/**
 * @title TradingLimits
 * @author Mento Team
 * @notice This library provides data structs and utility functions for
 * defining and verifying trading limits on the netflow of an asset.
 * There are three limits that can be enabled:
 * - L0: A timewindow based limit, verifies that:
 *       -1 * limit0 <= netflow0 <= limit0,
 *       for a netflow0 that resets every timespan0 seconds.
 * - L1: A timewindow based limit, verifies that:
 *       -1 * limit1 <= netflow1 <= limit1,
 *       for a netflow1 that resets every timespan1 second.
 * - LG: A global (or lifetime) limit that ensures that:
 *       -1 * limitGlobal <= netflowGlobal <= limitGlobal,
 *       for a netflowGlobal that doesn't reset until the
 *       limit is disabled.
 * @dev All contained functions are pure or view and marked internal to
 * be inlined on consuming contracts at compile time for gas efficiency.
 * Both State and Config structs are designed to be packed in one
 * storage slot each.
 * In order to pack both the state and config into one slot each,
 * some assumptions are made:
 * 1. limit{0,1,Global} and netflow{0,1,Global} are recorded with
 *    ZERO decimals precision to fit in an int48, while exact sub-unit
 *    remainders are tracked in SubflowState (int64 per window, supporting
 *    up to 18 decimals).
 * 2. netflow{0,1,Global} have to fit in int48, thus have to fit in the range:
 *    -140_737_488_355_328 to 140_737_488_355_328, which can cover most
 *    tokens of interest, but will break down for tokens which trade
 *    in large unit values.
 * 3. timespan{0,1} and lastUpdated{0,1} have to fit in int32 therefore
 *    the timestamps will overflow sometime in the year 2102.
 *
 * The library ensures that netflow0 and netflow1 are reset during
 * the update phase, but does not control how the full State gets
 * updated if the Config changes, this is left to the library consumer.
 */
library TradingLimits {
  uint8 private constant L0 = 1; // 0b001 Limit0
  uint8 private constant L1 = 2; // 0b010 Limit1
  uint8 private constant LG = 4; // 0b100 LimitGlobal
  int48 private constant MAX_INT48 = type(int48).max;
  int48 private constant MIN_INT48 = type(int48).min;

  /**
   * @notice Validate a trading limit configuration.
   * @dev Reverts if the configuration is malformed.
   * @param self the Config struct to check.
   */
  function validate(ITradingLimits.Config memory self) internal pure {
    require(self.flags & L1 == 0 || self.flags & L0 != 0, "L1 without L0 not allowed");
    require(self.flags & L0 == 0 || self.timestep0 > 0, "timestep0 can't be zero if active");
    require(self.flags & L1 == 0 || self.timestep1 > 0, "timestep1 can't be zero if active");
    // require(self.flags & L0 == 0 || self.limit0 > 0, "limit0 can't be zero if active");
    require(self.flags & L0 == 0 || self.limit0In > 0, "limit0In can't be zero if active");
    require(self.flags & L0 == 0 || self.limit0Out > 0, "limit0Out can't be zero if active");
    // require(self.flags & L1 == 0 || self.limit1 > 0, "limit1 can't be zero if active");
    require(self.flags & L1 == 0 || self.limit1In > 0, "limit1In can't be zero if active");
    require(self.flags & L1 == 0 || self.limit1Out > 0, "limit1Out can't be zero if active");
    require(self.flags & LG == 0 || self.limitGlobal > 0, "limitGlobal can't be zero if active");
    // require(self.flags & (L0 | L1) != 3 || self.limit0 < self.limit1, "limit1 must be greater than limit0");
    require(self.flags & (L0 | L1) != 3 || self.limit0In < self.limit1In, "limit1In must be greater than limit0In");
    require(self.flags & (L0 | L1) != 3 || self.limit0Out < self.limit1Out, "limit1Out must be greater than limit0Out");
    // require(self.flags & (L1 | LG) != 6 || self.limit1 < self.limitGlobal, "limitGlobal must be greater than limit1");
    // require(self.flags & (L0 | LG) != 5 || self.limit0 < self.limitGlobal, "limitGlobal must be greater than limit0");

    require(
      self.flags & (L1 | LG) != 6 || self.limit1In < self.limitGlobal,
      "limitGlobal must be greater than limit1In"
    );
    require(
      self.flags & (L1 | LG) != 6 || self.limit1Out < self.limitGlobal,
      "limitGlobal must be greater than limit1Out"
    );
    require(
      self.flags & (L0 | LG) != 5 || self.limit0In < self.limitGlobal,
      "limitGlobal must be greater than limit0In"
    );
    require(
      self.flags & (L0 | LG) != 5 || self.limit0Out < self.limitGlobal,
      "limitGlobal must be greater than limit0Out"
    );
  }

  /**
   * @notice Verify a trading limit State and SubflowState with a provided Config.
   * @dev Reverts if the limits are exceeded (including sub-unit remainders).
   * @param self the trading limit State to check.
   * @param subflow the sub-unit remainder SubflowState to check.
   * @param config the trading limit Config to check against.
   */
  function verify(
    ITradingLimits.State memory self,
    ITradingLimits.SubflowState memory subflow,
    ITradingLimits.Config memory config
  ) internal pure {
    if ((config.flags & L0) > 0) {
      if (_isOutflowExceeded(self.netflow0, subflow.subflow0, config.limit0Out)) {
        revert("L0Out Exceeded");
      }
      if (_isInflowExceeded(self.netflow0, subflow.subflow0, config.limit0In)) {
        revert("L0In Exceeded");
      }
    }
    if ((config.flags & L1) > 0) {
      if (_isOutflowExceeded(self.netflow1, subflow.subflow1, config.limit1Out)) {
        revert("L1Out Exceeded");
      }
      if (_isInflowExceeded(self.netflow1, subflow.subflow1, config.limit1In)) {
        revert("L1In Exceeded");
      }
    }
    if (
      (config.flags & LG) > 0 &&
      (_isOutflowExceeded(self.netflowGlobal, subflow.subflowGlobal, config.limitGlobal) ||
        _isInflowExceeded(self.netflowGlobal, subflow.subflowGlobal, config.limitGlobal))
    ) {
      revert("LG Exceeded");
    }
  }

  /**
   * @notice Reset an existing state and subflow state with a new config.
   * It keeps netflows and subflows of enabled limits and resets when disabled.
   * It resets all timestamp checkpoints to reset time-window limits on next swap.
   * @param self the trading limit state to reset.
   * @param subflow the sub-unit remainder state to reset.
   * @param config the updated config to reset against.
   * @return the reset state and subflow state.
   */
  function reset(
    ITradingLimits.State memory self,
    ITradingLimits.SubflowState memory subflow,
    ITradingLimits.Config memory config
  ) internal pure returns (ITradingLimits.State memory, ITradingLimits.SubflowState memory) {
    self.lastUpdated0 = 0;
    self.lastUpdated1 = 0;
    if (config.flags & L0 == 0) {
      self.netflow0 = 0;
      subflow.subflow0 = 0;
    }
    if (config.flags & L1 == 0) {
      self.netflow1 = 0;
      subflow.subflow1 = 0;
    }
    if (config.flags & LG == 0) {
      self.netflowGlobal = 0;
      subflow.subflowGlobal = 0;
    }
    return (self, subflow);
  }

  /**
   * @notice Updates a trading limit State and SubflowState with exact sub-unit precision.
   * @dev Reverts if decimals > 18 or if values cause int48 overflow/underflow.
   * @param self the trading limit State to update.
   * @param subflow the sub-unit remainder SubflowState to update.
   * @param config the trading limit Config for the provided State.
   * @param _deltaFlow the delta flow in raw token units to add to the netflow.
   * @param decimals the number of decimals the _deltaFlow is denominated in.
   * @return the updated State and SubflowState.
   */
  function update(
    ITradingLimits.State memory self,
    ITradingLimits.SubflowState memory subflow,
    ITradingLimits.Config memory config,
    int256 _deltaFlow,
    uint8 decimals
  ) internal view returns (ITradingLimits.State memory, ITradingLimits.SubflowState memory) {
    if (_deltaFlow == 0) {
      return (self, subflow);
    }

    require(decimals <= 18, "decimals too large");
    int256 unit = int256(10 ** uint256(decimals));
    int256 _deltaFlowUnits = _deltaFlow / unit;
    require(_deltaFlowUnits <= MAX_INT48, "dFlow too large");
    require(_deltaFlowUnits >= MIN_INT48, "dFlow too small");

    if (config.flags & L0 > 0) {
      if (block.timestamp > self.lastUpdated0 + config.timestep0) {
        self.netflow0 = 0;
        subflow.subflow0 = 0;
        self.lastUpdated0 = uint32(block.timestamp);
      }
      (self.netflow0, subflow.subflow0) = _addFlow(self.netflow0, subflow.subflow0, _deltaFlow, unit);

      if (config.flags & L1 > 0) {
        if (block.timestamp > self.lastUpdated1 + config.timestep1) {
          self.netflow1 = 0;
          subflow.subflow1 = 0;
          self.lastUpdated1 = uint32(block.timestamp);
        }
        (self.netflow1, subflow.subflow1) = _addFlow(self.netflow1, subflow.subflow1, _deltaFlow, unit);
      }
    }
    if (config.flags & LG > 0) {
      (self.netflowGlobal, subflow.subflowGlobal) = _addFlow(
        self.netflowGlobal,
        subflow.subflowGlobal,
        _deltaFlow,
        unit
      );
    }

    return (self, subflow);
  }

  function _isOutflowExceeded(int48 netflow, int64 subflow, int48 limitOut) private pure returns (bool) {
    int48 negLimit = -1 * limitOut;
    return netflow < negLimit || (netflow == negLimit && subflow < 0);
  }

  function _isInflowExceeded(int48 netflow, int64 subflow, int48 limitIn) private pure returns (bool) {
    return netflow > limitIn || (netflow == limitIn && subflow > 0);
  }

  function _addFlow(int48 netflow, int64 subflow, int256 deltaFlow, int256 unit) private pure returns (int48, int64) {
    int256 total = int256(netflow) * unit + int256(subflow) + deltaFlow;
    int256 nextNetflow = total / unit;
    require(nextNetflow >= MIN_INT48 && nextNetflow <= MAX_INT48, "int48 addition overflow");
    int256 nextSubflow = total % unit;
    return (int48(nextNetflow), int64(nextSubflow));
  }
}
