// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract AccountingToken is ERC20 {
    bool public taxed;
    bool public senderTaxed;
    bool public returnFalse;
    address public blocked;
    address public reentryTarget;
    bytes public reentryData;
    bool public reentrySucceeded;
    error TransferBlocked();

    constructor() ERC20("Mock accounting token", "MOCK") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setTaxed(bool value) external {
        taxed = value;
    }

    function setSenderTaxed(bool value) external {
        senderTaxed = value;
    }

    function setReturnFalse(bool value) external {
        returnFalse = value;
    }

    function setBlocked(address value) external {
        blocked = value;
    }

    function setReentry(address target, bytes calldata data) external {
        reentryTarget = target;
        reentryData = data;
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        if (returnFalse) return false;
        return super.transfer(to, value);
    }

    function _update(address from, address to, uint256 amount) internal override {
        if (to == blocked && blocked != address(0)) revert TransferBlocked();
        if (senderTaxed && from != address(0)) super._update(from, address(0), amount / 100);
        uint256 fee = taxed && from != address(0) ? amount / 100 : 0;
        if (fee != 0) super._update(from, address(0), fee);
        super._update(from, to, amount - fee);
        if (from != address(0) && reentryTarget != address(0)) {
            (reentrySucceeded,) = reentryTarget.call(reentryData);
        }
    }
}
