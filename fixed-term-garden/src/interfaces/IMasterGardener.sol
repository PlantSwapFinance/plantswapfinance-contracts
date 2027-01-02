// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice The functions of the PlantSwap MasterGardener (../MasterGardenerV2.sol) the fixed term gardens use.
interface IMasterGardener {
    function plant() external view returns (address);

    function poolInfo(uint256 pid)
        external
        view
        returns (
            address lpToken,
            uint256 allocPoint,
            uint256 lastRewardBlock,
            uint256 accPlantPerShare,
            uint16 depositFeeBP
        );

    function pendingPlant(uint256 pid, address user) external view returns (uint256);

    function deposit(uint256 pid, uint256 amount) external;

    function withdraw(uint256 pid, uint256 amount) external;
}
