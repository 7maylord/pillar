// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract LocalToken is ERC20 {
    uint8 private immutable precision;
    address public immutable owner;

    constructor(string memory symbol_, uint8 decimals_) ERC20(string.concat("Local mock ", symbol_), symbol_) {
        require(block.chainid == 31337, "Local chain only");
        precision = decimals_;
        owner = msg.sender;
    }

    function decimals() public view override returns (uint8) {
        return precision;
    }

    function mint(address to, uint256 amount) external {
        require(msg.sender == owner, "Only local owner");
        _mint(to, amount);
    }
}
