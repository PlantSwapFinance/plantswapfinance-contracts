// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IMasterGardener} from "./interfaces/IMasterGardener.sol";

/**
 * @title FixedTermGarden
 * @notice Stake PLANT for a fixed term and earn PLANT from a MasterGardener pool. One contract is deployed per term
 * (e.g. 6 months, 1 year, 3 years). Each deposit is a position with its own unlock time. Rewards can be claimed at
 * any time; the staked PLANT can be withdrawn once the position's term is over.
 *
 * @dev Design notes:
 * - The contract is itself the ERC20 "receipt" that its MasterGardener pool stakes (the MasterGardener accepts a token
 *   in one pool only, so PLANT cannot be added a second time). The garden mints one receipt per PLANT staked and
 *   deposits it in the pool. Receipts only move between this contract and the MasterGardener, so the garden is the
 *   only staker of its pool and receives all of its rewards. Users never hold receipts.
 * - The staked PLANT stays in this contract. No function lets the owner, or anyone else, move a user's PLANT.
 * - Every PLANT the contract holds beyond `totalStaked + rewardReserve` is a reward not shared out yet: pool rewards,
 *   and any PLANT sent here directly, which is shared between the stakers.
 * - Positions keep earning after their unlock time, until they are withdrawn.
 * - The pool must have no deposit fee: with one, deposits revert (withdrawals are not affected).
 */
contract FixedTermGarden is ERC20, Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Bounds of `term`, a guard against a deploy typo.
    uint256 public constant MIN_TERM = 1 days;
    uint256 public constant MAX_TERM = 4 * 365 days;

    uint256 private constant PRECISION = 1e18;

    struct Position {
        /// PLANT staked, 0 once withdrawn.
        uint128 amount;
        /// Timestamp from which it can be withdrawn.
        uint64 unlockTime;
    }

    struct User {
        /// PLANT staked over all positions.
        uint256 amount;
        /// `accRewardPerShare` up to which the user was paid.
        uint256 accPaid;
    }

    IMasterGardener public immutable masterGardener;
    /// @notice PLANT, both the staked and the reward token.
    IERC20 public immutable plant;
    /// @notice Lock of each deposit, in seconds.
    uint256 public immutable term;

    /// @notice MasterGardener pool of this garden. Only meaningful once `activated`.
    uint256 public pid;
    /// @notice True once the garden is linked to its pool.
    bool public activated;
    /// @notice True while the owner stops new deposits. Claims and withdrawals always work.
    bool public depositsPaused;
    /// @notice True once the owner lifted every lock. Cannot be undone.
    bool public released;

    /// @notice PLANT staked by all users.
    uint256 public totalStaked;
    /// @notice Rewards shared out between the stakers and not paid yet.
    uint256 public rewardReserve;
    /// @notice Rewards per PLANT staked since the start, times 1e18.
    uint256 public accRewardPerShare;

    mapping(address account => User) public users;
    mapping(address account => Position[]) private _positions;

    event Activated(uint256 indexed pid);
    event Deposited(address indexed user, uint256 indexed positionId, uint256 amount, uint256 unlockTime);
    event Withdrawn(address indexed user, uint256 indexed positionId, uint256 amount);
    event RewardPaid(address indexed user, uint256 amount);
    event DepositsPaused(bool paused);
    event Released();
    event TokensRescued(address indexed token, address indexed to, uint256 amount);

    error InvalidTerm(uint256 term);
    error AlreadyActivated();
    error NotActivated();
    error WrongPool(uint256 pid);
    error DepositsClosed();
    error ZeroAmount();
    error AmountTooLarge();
    error UnknownPosition(uint256 positionId);
    error PositionLocked(uint256 unlockTime);
    error ReceiptNotTransferable();
    error CannotRescue();
    error RenounceDisabled();

    constructor(
        IMasterGardener masterGardener_,
        uint256 term_,
        string memory name_,
        string memory symbol_,
        address owner_
    ) ERC20(name_, symbol_) Ownable(owner_) {
        if (term_ < MIN_TERM || term_ > MAX_TERM) revert InvalidTerm(term_);
        masterGardener = masterGardener_;
        plant = IERC20(masterGardener_.plant());
        term = term_;
        _approve(address(this), address(masterGardener_), type(uint256).max);
    }

    // ------------------------------------------------------------------ users

    /// @notice Links the garden to its pool, after the MasterGardener owner added this contract's address as a pool.
    /// @dev Anyone can call it: the pool is checked, and the MasterGardener allows one pool per token.
    function activate(uint256 pid_) external {
        if (activated) revert AlreadyActivated();
        (address lpToken,,,,) = masterGardener.poolInfo(pid_);
        if (lpToken != address(this)) revert WrongPool(pid_);
        pid = pid_;
        activated = true;
        emit Activated(pid_);
    }

    /// @notice Locks `amount` PLANT for `term` seconds in a new position. Also pays the caller's rewards so far.
    function deposit(uint256 amount) external nonReentrant returns (uint256 positionId) {
        if (!activated) revert NotActivated();
        if (depositsPaused || released) revert DepositsClosed();
        if (amount == 0) revert ZeroAmount();
        if (amount > type(uint128).max) revert AmountTooLarge();

        // Staking the new receipts also pays the garden the rewards of the receipts staked before.
        _mint(address(this), amount);
        masterGardener.deposit(pid, amount);
        // Before the PLANT of the user comes in: it must not be counted as a reward.
        _shareOutRewards();
        _payRewards(msg.sender);

        uint256 unlockTime = block.timestamp + term;
        positionId = _positions[msg.sender].length;
        // forge-lint: disable-next-line(unsafe-typecast)
        _positions[msg.sender].push(Position({amount: uint128(amount), unlockTime: uint64(unlockTime)}));
        users[msg.sender].amount += amount;
        totalStaked += amount;
        plant.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, positionId, amount, unlockTime);
    }

    /// @notice Pays the caller's rewards. The positions stay locked.
    function claim() external nonReentrant {
        if (!activated) revert NotActivated();
        masterGardener.deposit(pid, 0);
        _shareOutRewards();
        _payRewards(msg.sender);
    }

    /// @notice Returns the PLANT of a position whose term is over, and pays the caller's rewards.
    function withdraw(uint256 positionId) external nonReentrant {
        uint256 amount = _checkWithdrawable(msg.sender, positionId);
        masterGardener.withdraw(pid, amount);
        _burn(address(this), amount);
        _shareOutRewards();
        _close(msg.sender, positionId, amount);
    }

    /// @notice Same as `withdraw` without calling the MasterGardener, in case it ever fails. The caller gives up the
    /// rewards the garden has not collected from the pool yet; the other stakers get them.
    /// @dev The receipts of the position stay in the pool, which changes nothing: the garden is its only staker.
    function emergencyWithdraw(uint256 positionId) external nonReentrant {
        uint256 amount = _checkWithdrawable(msg.sender, positionId);
        _close(msg.sender, positionId, amount);
    }

    // ------------------------------------------------------------------ views

    /// @notice Every position of `account`, by position id. Withdrawn ones have an amount of 0.
    function positionsOf(address account) external view returns (Position[] memory) {
        return _positions[account];
    }

    /// @notice PLANT staked by `account` over all positions.
    function stakedOf(address account) external view returns (uint256) {
        return users[account].amount;
    }

    /// @notice Rewards `account` would get by claiming now.
    function pendingReward(address account) external view returns (uint256) {
        User storage user = users[account];
        if (user.amount == 0) return 0;
        uint256 incoming = _unsharedRewards() + masterGardener.pendingPlant(pid, address(this));
        uint256 acc = accRewardPerShare + incoming * PRECISION / totalStaked;
        return user.amount * (acc - user.accPaid) / PRECISION;
    }

    /// @notice True when `deposit` is accepted.
    function depositsOpen() external view returns (bool) {
        return activated && !depositsPaused && !released;
    }

    // ------------------------------------------------------------------ owner

    /// @notice Stops or reopens new deposits. Claims and withdrawals are not affected.
    function setDepositsPaused(bool paused) external onlyOwner {
        depositsPaused = paused;
        emit DepositsPaused(paused);
    }

    /// @notice Lifts every lock at once and closes deposits for good, e.g. to wind the garden down. Cannot be undone.
    function release() external onlyOwner {
        released = true;
        emit Released();
    }

    /// @notice Sends out a token received by mistake. Never PLANT, which belongs to the stakers.
    function rescueTokens(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (address(token) == address(plant) || address(token) == address(this)) revert CannotRescue();
        token.safeTransfer(to, amount);
        emit TokensRescued(address(token), to, amount);
    }

    /// @dev Without an owner nobody could call `release`.
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    // --------------------------------------------------------------- internal

    function _checkWithdrawable(address account, uint256 positionId) private view returns (uint256 amount) {
        if (positionId >= _positions[account].length) revert UnknownPosition(positionId);
        Position storage position = _positions[account][positionId];
        amount = position.amount;
        if (amount == 0) revert UnknownPosition(positionId);
        if (!released && block.timestamp < position.unlockTime) revert PositionLocked(position.unlockTime);
    }

    function _close(address account, uint256 positionId, uint256 amount) private {
        _payRewards(account);
        _positions[account][positionId].amount = 0;
        users[account].amount -= amount;
        totalStaked -= amount;
        plant.safeTransfer(account, amount);
        emit Withdrawn(account, positionId, amount);
    }

    function _unsharedRewards() private view returns (uint256) {
        return plant.balanceOf(address(this)) - totalStaked - rewardReserve;
    }

    /// @dev With no staker, the rewards wait for the next one.
    function _shareOutRewards() private {
        if (totalStaked == 0) return;
        uint256 rewards = _unsharedRewards();
        rewardReserve += rewards;
        accRewardPerShare += rewards * PRECISION / totalStaked;
    }

    /// @dev Must run before the user's amount changes. Rounds down, so the payouts never exceed `rewardReserve`.
    function _payRewards(address account) private {
        User storage user = users[account];
        uint256 reward = user.amount * (accRewardPerShare - user.accPaid) / PRECISION;
        user.accPaid = accRewardPerShare;
        if (reward == 0) return;
        rewardReserve -= reward;
        plant.safeTransfer(account, reward);
        emit RewardPaid(account, reward);
    }

    /// @dev Receipts are minted to and burned from this contract, and move to and from the MasterGardener only.
    function _update(address from, address to, uint256 value) internal override {
        address garden = address(this);
        address master = address(masterGardener);
        bool allowed = from == garden ? (to == master || to == address(0)) : (from == master || from == address(0));
        if (!allowed || (from != garden && to != garden)) revert ReceiptNotTransferable();
        super._update(from, to, value);
    }
}
