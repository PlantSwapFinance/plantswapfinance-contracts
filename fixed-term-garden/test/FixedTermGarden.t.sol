// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {FixedTermGarden} from "../src/FixedTermGarden.sol";
import {IMasterGardener} from "../src/interfaces/IMasterGardener.sol";
import {DeployFixedTermGardens} from "../script/DeployFixedTermGardens.s.sol";
import {MockMasterGardener, MockToken} from "./mocks/Mocks.sol";

contract FixedTermGardenTest is Test {
    uint256 constant TERM = 182 days;
    uint256 constant PER_BLOCK = 0.02e18;

    MockToken plant;
    MockMasterGardener master;
    FixedTermGarden garden;
    uint256 pid;
    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function setUp() public {
        plant = new MockToken();
        master = new MockMasterGardener(plant, PER_BLOCK);
        garden = new FixedTermGarden(IMasterGardener(address(master)), TERM, "Fixed", "fPLANT", owner);
        pid = master.add(100, garden, 0);
        garden.activate(pid);
        _fund(alice);
        _fund(bob);
    }

    function _fund(address user) internal {
        plant.mint(user, 1_000e18);
        vm.prank(user);
        plant.approve(address(garden), type(uint256).max);
    }

    function _deposit(address user, uint256 amount) internal returns (uint256) {
        vm.prank(user);
        return garden.deposit(amount);
    }

    function _claim(address user) internal returns (uint256 received) {
        uint256 before = plant.balanceOf(user);
        vm.prank(user);
        garden.claim();
        return plant.balanceOf(user) - before;
    }

    // ----------------------------------------------------------- activation

    function test_activate_checksThePoolAndHappensOnce() public {
        FixedTermGarden other = new FixedTermGarden(IMasterGardener(address(master)), TERM, "B", "B", owner);
        vm.expectRevert(FixedTermGarden.NotActivated.selector);
        other.deposit(1);
        vm.expectRevert(FixedTermGarden.NotActivated.selector);
        other.claim();
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.WrongPool.selector, pid));
        other.activate(pid);
        uint256 otherPid = master.add(50, other, 0);
        vm.prank(alice);
        other.activate(otherPid);
        assertEq(other.pid(), otherPid);
        vm.expectRevert(FixedTermGarden.AlreadyActivated.selector);
        other.activate(otherPid);
    }

    function test_constructor_rejectsBadTerms() public {
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.InvalidTerm.selector, 182));
        new FixedTermGarden(IMasterGardener(address(master)), 182, "B", "B", owner);
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.InvalidTerm.selector, 5 * 365 days));
        new FixedTermGarden(IMasterGardener(address(master)), 5 * 365 days, "B", "B", owner);
    }

    // ----------------------------------------------------------------- lock

    function test_withdraw_onlyAfterTheTerm() public {
        uint256 unlockTime = block.timestamp + TERM;
        uint256 id = _deposit(alice, 100e18);

        vm.warp(unlockTime - 1);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.PositionLocked.selector, unlockTime));
        garden.withdraw(id);
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.PositionLocked.selector, unlockTime));
        garden.emergencyWithdraw(id);

        vm.warp(unlockTime);
        garden.withdraw(id);
        assertEq(plant.balanceOf(alice), 1_000e18);
        assertEq(garden.totalStaked(), 0);
        assertEq(garden.totalSupply(), 0);

        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.UnknownPosition.selector, id));
        garden.withdraw(id);
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.UnknownPosition.selector, 7));
        garden.withdraw(7);
        vm.stopPrank();
    }

    function test_eachDepositHasItsOwnUnlockTime() public {
        uint256 start = vm.getBlockTimestamp();
        uint256 first = _deposit(alice, 100e18);
        vm.warp(start + 100 days);
        uint256 second = _deposit(alice, 50e18);

        FixedTermGarden.Position[] memory positions = garden.positionsOf(alice);
        assertEq(positions.length, 2);
        assertEq(positions[first].unlockTime, start + TERM);
        assertEq(positions[second].unlockTime, start + 100 days + TERM);

        vm.warp(start + TERM);
        vm.startPrank(alice);
        garden.withdraw(first);
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.PositionLocked.selector, start + 100 days + TERM));
        garden.withdraw(second);
        vm.stopPrank();
        assertEq(garden.stakedOf(alice), 50e18);
        assertEq(garden.positionsOf(alice)[first].amount, 0);
    }

    function test_positionsBelongToTheirUser() public {
        uint256 id = _deposit(alice, 100e18);
        vm.warp(block.timestamp + TERM);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FixedTermGarden.UnknownPosition.selector, id));
        garden.withdraw(id);
    }

    // -------------------------------------------------------------- rewards

    function test_rewards_areSharedByStake() public {
        _deposit(alice, 300e18);
        vm.roll(block.number + 100);
        // The first 100 blocks are all for alice; this deposit collects them.
        _deposit(bob, 100e18);
        vm.roll(block.number + 100);

        uint256 pendingAlice = garden.pendingReward(alice);
        assertApproxEqAbs(pendingAlice, 100 * PER_BLOCK + 75 * PER_BLOCK, 1e9);
        assertApproxEqAbs(garden.pendingReward(bob), 25 * PER_BLOCK, 1e9);

        assertEq(_claim(alice), pendingAlice);
        assertApproxEqAbs(_claim(bob), 25 * PER_BLOCK, 1e9);
        assertEq(garden.pendingReward(alice), 0);
    }

    function test_deposit_paysTheRewardsSoFarAndKeepsThePrincipalApart() public {
        _deposit(alice, 100e18);
        vm.roll(block.number + 10);
        uint256 pending = garden.pendingReward(alice);
        assertGt(pending, 0);
        _deposit(alice, 200e18);
        assertEq(plant.balanceOf(alice), 700e18 + pending);
        assertEq(garden.totalStaked(), 300e18);
        assertEq(garden.pendingReward(alice), 0);
    }

    function test_plantSentDirectly_isSharedBetweenStakers() public {
        _deposit(alice, 300e18);
        _deposit(bob, 100e18);
        plant.mint(address(garden), 40e18);
        assertApproxEqAbs(garden.pendingReward(alice), 30e18, 1e9);
        assertApproxEqAbs(_claim(bob), 10e18, 1e9);
        assertApproxEqAbs(_claim(alice), 30e18, 1e9);
    }

    function test_positionsKeepEarningAfterTheTerm() public {
        _deposit(alice, 100e18);
        vm.warp(block.timestamp + TERM * 2);
        vm.roll(block.number + 10);
        assertApproxEqAbs(garden.pendingReward(alice), 10 * PER_BLOCK, 1e9);
    }

    function test_noRewardsWithoutAllocation_butPrincipalIsSafe() public {
        uint256 id = _deposit(alice, 100e18);
        master.add(1, plant, 0);
        master.set(pid, 0, 0);
        vm.roll(block.number + 100);
        vm.warp(block.timestamp + TERM);
        vm.prank(alice);
        garden.withdraw(id);
        assertEq(plant.balanceOf(alice), 1_000e18);
    }

    // ------------------------------------------------------ MasterGardener

    function test_poolDepositFee_blocksDepositsOnly() public {
        uint256 id = _deposit(alice, 100e18);
        master.set(pid, 100, 100);
        vm.prank(bob);
        vm.expectRevert(FixedTermGarden.ReceiptNotTransferable.selector);
        garden.deposit(100e18);
        assertEq(plant.balanceOf(bob), 1_000e18);

        vm.warp(block.timestamp + TERM);
        _claim(alice);
        vm.prank(alice);
        garden.withdraw(id);
        assertEq(plant.balanceOf(alice), 1_000e18);
    }

    function test_emergencyWithdraw_worksWhenTheMasterGardenerFails() public {
        uint256 idAlice = _deposit(alice, 100e18);
        uint256 idBob = _deposit(bob, 100e18);
        vm.roll(block.number + 100);
        vm.warp(block.timestamp + TERM);
        master.setBroken(true);

        vm.startPrank(alice);
        vm.expectRevert("broken");
        garden.withdraw(idAlice);
        garden.emergencyWithdraw(idAlice);
        vm.stopPrank();
        assertEq(plant.balanceOf(alice), 1_000e18);

        // What alice gave up goes to bob, and normal withdrawals still add up.
        master.setBroken(false);
        vm.prank(bob);
        garden.withdraw(idBob);
        assertApproxEqAbs(plant.balanceOf(bob), 1_000e18 + 100 * PER_BLOCK, 1e9);

        // Rewards earned by the receipts left behind wait for the next staker.
        vm.roll(block.number + 10);
        _deposit(alice, 1e18);
        assertApproxEqAbs(garden.pendingReward(alice), 10 * PER_BLOCK, 1e9);
    }

    function test_receiptsCannotReachUsers() public {
        _deposit(alice, 100e18);
        vm.prank(address(master));
        vm.expectRevert(FixedTermGarden.ReceiptNotTransferable.selector);
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        garden.transfer(alice, 1);
        assertEq(garden.balanceOf(address(master)), 100e18);
    }

    // ---------------------------------------------------------------- owner

    function test_release_liftsEveryLockAndClosesDeposits() public {
        uint256 id = _deposit(alice, 100e18);
        vm.prank(owner);
        garden.release();
        assertFalse(garden.depositsOpen());
        vm.prank(alice);
        garden.withdraw(id);
        assertEq(plant.balanceOf(alice), 1_000e18);
        vm.prank(alice);
        vm.expectRevert(FixedTermGarden.DepositsClosed.selector);
        garden.deposit(1e18);
    }

    function test_pause_stopsDepositsOnly() public {
        uint256 id = _deposit(alice, 100e18);
        vm.prank(owner);
        garden.setDepositsPaused(true);
        vm.prank(bob);
        vm.expectRevert(FixedTermGarden.DepositsClosed.selector);
        garden.deposit(1e18);
        _claim(alice);
        vm.warp(block.timestamp + TERM);
        vm.prank(alice);
        garden.withdraw(id);
        vm.prank(owner);
        garden.setDepositsPaused(false);
        _deposit(bob, 1e18);
    }

    function test_owner_cannotTakePlant() public {
        _deposit(alice, 100e18);
        MockToken stray = new MockToken();
        stray.mint(address(garden), 5e18);

        vm.startPrank(owner);
        vm.expectRevert(FixedTermGarden.CannotRescue.selector);
        garden.rescueTokens(plant, owner, 1);
        vm.expectRevert(FixedTermGarden.CannotRescue.selector);
        garden.rescueTokens(garden, owner, 1);
        garden.rescueTokens(stray, owner, 5e18);
        vm.expectRevert(FixedTermGarden.RenounceDisabled.selector);
        garden.renounceOwnership();
        vm.stopPrank();
        assertEq(stray.balanceOf(owner), 5e18);
    }

    function test_ownerFunctions_rejectOthers() public {
        bytes memory denied = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice);
        vm.startPrank(alice);
        vm.expectRevert(denied);
        garden.release();
        vm.expectRevert(denied);
        garden.setDepositsPaused(true);
        vm.expectRevert(denied);
        garden.rescueTokens(plant, alice, 1);
        vm.stopPrank();
    }

    // ----------------------------------------------------------------- fuzz

    function testFuzz_everyoneGetsPrincipalAndAtMostTheRewards(uint96 a, uint96 b, uint16 blocks1, uint16 blocks2)
        public
    {
        uint256 amountA = bound(a, 1, 1e27);
        uint256 amountB = bound(b, 1, 1e27);
        plant.mint(alice, amountA);
        plant.mint(bob, amountB);
        uint256 startA = plant.balanceOf(alice);
        uint256 startB = plant.balanceOf(bob);

        uint256 idA = _deposit(alice, amountA);
        vm.roll(block.number + blocks1);
        uint256 idB = _deposit(bob, amountB);
        vm.roll(block.number + blocks2);
        vm.warp(block.timestamp + TERM);
        vm.prank(alice);
        garden.withdraw(idA);
        vm.prank(bob);
        garden.withdraw(idB);

        assertGe(plant.balanceOf(alice), startA);
        assertGe(plant.balanceOf(bob), startB);
        uint256 paid = plant.balanceOf(alice) - startA + plant.balanceOf(bob) - startB;
        assertLe(paid, (uint256(blocks1) + blocks2) * PER_BLOCK);
    }
}

/// @dev Random deposits, claims, withdrawals, emergency withdrawals and direct PLANT transfers by a few users.
contract Handler is Test {
    FixedTermGarden public garden;
    MockToken public plant;
    address[3] public actors = [address(0xA1), address(0xA2), address(0xA3)];

    constructor(FixedTermGarden garden_, MockToken plant_) {
        garden = garden_;
        plant = plant_;
        for (uint256 i; i < actors.length; ++i) {
            vm.prank(actors[i]);
            plant.approve(address(garden), type(uint256).max);
        }
    }

    modifier step(uint256 blocks) {
        vm.roll(vm.getBlockNumber() + blocks % 1000);
        vm.warp(vm.getBlockTimestamp() + (blocks % 1000) * 1 hours);
        _;
    }

    function deposit(uint256 who, uint256 amount, uint256 blocks) external step(blocks) {
        address user = actors[who % 3];
        amount = bound(amount, 1, 1e25);
        plant.mint(user, amount);
        vm.prank(user);
        garden.deposit(amount);
    }

    function claim(uint256 who, uint256 blocks) external step(blocks) {
        vm.prank(actors[who % 3]);
        garden.claim();
    }

    function withdraw(uint256 who, uint256 id, bool emergency, uint256 blocks) external step(blocks) {
        address user = actors[who % 3];
        FixedTermGarden.Position[] memory positions = garden.positionsOf(user);
        if (positions.length == 0) return;
        id %= positions.length;
        if (positions[id].amount == 0 || positions[id].unlockTime > vm.getBlockTimestamp()) return;
        vm.prank(user);
        if (emergency) garden.emergencyWithdraw(id);
        else garden.withdraw(id);
    }

    function donate(uint256 amount) external {
        plant.mint(address(garden), bound(amount, 1, 1e22));
    }

    function exitAll() external {
        for (uint256 i; i < actors.length; ++i) {
            FixedTermGarden.Position[] memory positions = garden.positionsOf(actors[i]);
            for (uint256 id; id < positions.length; ++id) {
                if (positions[id].amount == 0) continue;
                uint256 before = plant.balanceOf(actors[i]);
                vm.prank(actors[i]);
                garden.withdraw(id);
                require(plant.balanceOf(actors[i]) >= before + positions[id].amount, "principal not returned");
            }
        }
    }
}

contract FixedTermGardenInvariantTest is Test {
    FixedTermGarden garden;
    MockToken plant;
    MockMasterGardener master;
    Handler handler;

    function setUp() public {
        plant = new MockToken();
        master = new MockMasterGardener(plant, 0.02e18);
        garden = new FixedTermGarden(IMasterGardener(address(master)), 30 days, "Fixed", "fPLANT", address(this));
        garden.activate(master.add(100, garden, 0));
        handler = new Handler(garden, plant);
        bytes4[] memory selectors = new bytes4[](4);
        selectors[0] = Handler.deposit.selector;
        selectors[1] = Handler.claim.selector;
        selectors[2] = Handler.withdraw.selector;
        selectors[3] = Handler.donate.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
        targetContract(address(handler));
    }

    function invariant_stakesAreBacked() public view {
        uint256 staked;
        uint256 pending;
        for (uint256 i; i < 3; ++i) {
            address actor = handler.actors(i);
            uint256 sum;
            FixedTermGarden.Position[] memory positions = garden.positionsOf(actor);
            for (uint256 id; id < positions.length; ++id) {
                sum += positions[id].amount;
            }
            assertEq(sum, garden.stakedOf(actor));
            staked += sum;
            pending += garden.pendingReward(actor);
        }
        assertEq(staked, garden.totalStaked());
        assertGe(plant.balanceOf(address(garden)), garden.totalStaked() + garden.rewardReserve());
        assertGe(garden.balanceOf(address(master)), garden.totalStaked());
        uint256 available = plant.balanceOf(address(garden)) - garden.totalStaked()
            + master.pendingPlant(garden.pid(), address(garden));
        assertLe(pending, available);
    }

    function afterInvariant() public {
        garden.release();
        handler.exitAll();
        assertEq(garden.totalStaked(), 0);
    }
}

/// @dev Against the real MasterGardener and PLANT: BSC_RPC_URL=... forge test --match-contract Fork
contract FixedTermGardenForkTest is Test {
    address constant MASTER = 0x350c56f201f5BcB23F019748123a02e53F8039C4;
    address constant OWNER = 0x54195fd92Ce010B4273A5948A1061b40Dd944De4;

    function test_fork_addPoolsStakeAndWithdraw() public {
        string memory rpc = vm.envOr("BSC_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        FixedTermGarden[3] memory gardens = new DeployFixedTermGardens().run();
        IMasterGardenerAdmin master = IMasterGardenerAdmin(MASTER);
        address alice = makeAddr("alice");

        for (uint256 i; i < 3; ++i) {
            FixedTermGarden garden = gardens[i];
            assertEq(garden.owner(), OWNER);
            uint256 pid = master.poolLength();
            vm.prank(OWNER);
            master.add(100, address(garden), 0, true);
            garden.activate(pid);

            deal(address(garden.plant()), alice, 1_000e18);
            vm.startPrank(alice);
            garden.plant().approve(address(garden), 1_000e18);
            uint256 id = garden.deposit(1_000e18);
            vm.roll(vm.getBlockNumber() + 1_000);
            uint256 pending = garden.pendingReward(alice);
            assertApproxEqRel(
                pending, 1_000 * master.plantPerBlock() * 100 / master.totalAllocPoint(), 0.0001e18, "pool rewards"
            );
            garden.claim();
            assertEq(garden.plant().balanceOf(alice), pending);

            vm.expectPartialRevert(FixedTermGarden.PositionLocked.selector);
            garden.withdraw(id);
            vm.warp(vm.getBlockTimestamp() + garden.term());
            garden.withdraw(id);
            assertEq(garden.plant().balanceOf(alice), 1_000e18 + pending);
            vm.stopPrank();
        }
    }
}

interface IMasterGardenerAdmin {
    function add(uint256 allocPoint, address lpToken, uint16 depositFeeBP, bool withUpdate) external;
    function poolLength() external view returns (uint256);
    function plantPerBlock() external view returns (uint256);
    function totalAllocPoint() external view returns (uint256);
}
