// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract MockToken is ERC20 {
    constructor() ERC20("Plant", "PLANT") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Port to Solidity 0.8 of the pool logic of ../../../MasterGardenerV2.sol, plus a switch that makes it fail.
/// The fork test runs against the real one.
contract MockMasterGardener {
    struct UserInfo {
        uint256 amount;
        uint256 rewardDebt;
    }

    struct PoolInfo {
        IERC20 lpToken;
        uint256 allocPoint;
        uint256 lastRewardBlock;
        uint256 accPlantPerShare;
        uint16 depositFeeBP;
    }

    MockToken public plant;
    uint256 public plantPerBlock;
    uint256 public totalAllocPoint;
    PoolInfo[] public poolInfo;
    mapping(uint256 => mapping(address => UserInfo)) public userInfo;
    bool public broken;

    constructor(MockToken plant_, uint256 plantPerBlock_) {
        plant = plant_;
        plantPerBlock = plantPerBlock_;
    }

    function setBroken(bool broken_) external {
        broken = broken_;
    }

    function add(uint256 allocPoint, IERC20 lpToken, uint16 depositFeeBP) external returns (uint256) {
        totalAllocPoint += allocPoint;
        poolInfo.push(PoolInfo(lpToken, allocPoint, block.number, 0, depositFeeBP));
        return poolInfo.length - 1;
    }

    function set(uint256 pid, uint256 allocPoint, uint16 depositFeeBP) external {
        updatePool(pid);
        totalAllocPoint = totalAllocPoint - poolInfo[pid].allocPoint + allocPoint;
        poolInfo[pid].allocPoint = allocPoint;
        poolInfo[pid].depositFeeBP = depositFeeBP;
    }

    function pendingPlant(uint256 pid, address account) external view returns (uint256) {
        PoolInfo storage pool = poolInfo[pid];
        UserInfo storage user = userInfo[pid][account];
        uint256 acc = pool.accPlantPerShare;
        uint256 lpSupply = pool.lpToken.balanceOf(address(this));
        if (block.number > pool.lastRewardBlock && lpSupply != 0) {
            acc += _reward(pool) * 1e12 / lpSupply;
        }
        return user.amount * acc / 1e12 - user.rewardDebt;
    }

    function updatePool(uint256 pid) public {
        PoolInfo storage pool = poolInfo[pid];
        if (block.number <= pool.lastRewardBlock) return;
        uint256 lpSupply = pool.lpToken.balanceOf(address(this));
        if (lpSupply != 0 && pool.allocPoint != 0) {
            uint256 reward = _reward(pool);
            plant.mint(address(this), reward);
            pool.accPlantPerShare += reward * 1e12 / lpSupply;
        }
        pool.lastRewardBlock = block.number;
    }

    function deposit(uint256 pid, uint256 amount) external {
        require(!broken, "broken");
        PoolInfo storage pool = poolInfo[pid];
        UserInfo storage user = userInfo[pid][msg.sender];
        updatePool(pid);
        _pay(user.amount * pool.accPlantPerShare / 1e12 - user.rewardDebt);
        if (amount > 0) {
            pool.lpToken.transferFrom(msg.sender, address(this), amount);
            uint256 fee = amount * pool.depositFeeBP / 10_000;
            if (fee > 0) pool.lpToken.transfer(address(0xFEE), fee);
            user.amount += amount - fee;
        }
        user.rewardDebt = user.amount * pool.accPlantPerShare / 1e12;
    }

    function withdraw(uint256 pid, uint256 amount) external {
        require(!broken, "broken");
        PoolInfo storage pool = poolInfo[pid];
        UserInfo storage user = userInfo[pid][msg.sender];
        require(user.amount >= amount, "withdraw: not good");
        updatePool(pid);
        _pay(user.amount * pool.accPlantPerShare / 1e12 - user.rewardDebt);
        user.amount -= amount;
        pool.lpToken.transfer(msg.sender, amount);
        user.rewardDebt = user.amount * pool.accPlantPerShare / 1e12;
    }

    function _reward(PoolInfo storage pool) private view returns (uint256) {
        return (block.number - pool.lastRewardBlock) * plantPerBlock * pool.allocPoint / totalAllocPoint;
    }

    function _pay(uint256 pending) private {
        uint256 balance = plant.balanceOf(address(this));
        if (pending > 0) plant.transfer(msg.sender, pending > balance ? balance : pending);
    }
}
