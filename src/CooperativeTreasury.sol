// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { AccessControl } from "@openzeppelin/contracts/access/AccessControl.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title CooperativeTreasury
/// @notice Shared cooperative treasury with on-chain member shares,
///         pull-based withdrawals, and explicit remainder accounting.
/// @dev Shares are denominated in basis points where 10,000 = 100%.
contract CooperativeTreasury is AccessControl, ReentrancyGuard {
    bytes32 public constant COOPERATIVE_ADMIN_ROLE = keccak256("COOPERATIVE_ADMIN_ROLE");

    uint256 public constant TOTAL_SHARES = 10_000;

    struct Member {
        uint256 share;
        bool active;
    }

    /// @notice Current member information.
    mapping(address => Member) public members;

    /// @notice Amount each member is currently entitled to withdraw.
    mapping(address => uint256) public pendingWithdrawals;

    /// @notice Tracks all addresses ever registered.
    ///         Inactive addresses remain here for auditability.
    address[] private memberList;

    /// @notice Sum of shares of all currently active members.
    uint256 public totalActiveShares;

    /// @notice Amount left over after integer share division.
    ///         This is carried into the next distribution.
    uint256 public carriedRemainder;

    uint256 public totalReceived;
    uint256 public totalDistributed;

    event MemberAdded(address indexed member, uint256 share);

    event MemberRemoved(address indexed member, uint256 shareRedistributed);

    event SharesUpdated(address indexed member, uint256 oldShare, uint256 newShare);

    event PaymentReceived(address indexed payer, uint256 amount);

    event PaymentDistributed(
        uint256 amount, uint256 distributableAmount, uint256 distributedAmount, uint256 remainder
    );

    event Withdrawal(address indexed member, uint256 amount);

    error ZeroAddress();
    error MemberAlreadyActive();
    error MemberNotActive();
    error InvalidShare();
    error InvalidSharesArray();
    error InvalidRebalanceAddress();
    error CannotRemoveLastMember();
    error InsufficientShare();
    error NothingToWithdraw();
    error TransferFailed();
    error SharesMustEqualTotal();
    error DuplicateMember();

    constructor(address admin) {
        if (admin == address(0)) {
            revert ZeroAddress();
        }

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(COOPERATIVE_ADMIN_ROLE, admin);
    }

    // =============================================================
    //                     MEMBER MANAGEMENT
    // =============================================================

    /// @notice Add the first cooperative member.
    /// @dev The first member must receive 100% of the shares.
    function addInitialMember(address member) external onlyRole(COOPERATIVE_ADMIN_ROLE) {
        if (member == address(0)) {
            revert ZeroAddress();
        }

        if (members[member].active) {
            revert MemberAlreadyActive();
        }

        if (totalActiveShares != 0) {
            revert InvalidRebalanceAddress();
        }

        members[member] = Member({ share: TOTAL_SHARES, active: true });

        totalActiveShares = TOTAL_SHARES;
        memberList.push(member);

        emit MemberAdded(member, TOTAL_SHARES);
    }

    /// @notice Add a member while taking their share from an existing member.
    /// @dev This keeps total active shares exactly equal to 10,000.
    ///
    /// Example:
    /// Alice = 10,000
    /// add Bob with 2,000 rebalanceFrom Alice
    /// Result:
    /// Alice = 8,000
    /// Bob   = 2,000
    function addMember(address member, uint256 share, address rebalanceFrom)
        external
        onlyRole(COOPERATIVE_ADMIN_ROLE)
    {
        if (member == address(0) || rebalanceFrom == address(0)) {
            revert ZeroAddress();
        }

        if (members[member].active) {
            revert MemberAlreadyActive();
        }

        if (!members[rebalanceFrom].active) {
            revert MemberNotActive();
        }

        if (share == 0 || share > TOTAL_SHARES) {
            revert InvalidShare();
        }

        if (members[rebalanceFrom].share < share) {
            revert InsufficientShare();
        }

        members[rebalanceFrom].share -= share;

        members[member] = Member({ share: share, active: true });

        // totalActiveShares does not change.
        memberList.push(member);

        emit SharesUpdated(
            rebalanceFrom, members[rebalanceFrom].share + share, members[rebalanceFrom].share
        );

        emit MemberAdded(member, share);

        _requireFixedTotal();
    }

    /// @notice Remove a member and redistribute their existing share.
    /// @dev The removed member receives no share from future payments.
    function removeMember(address member, address redistributeTo)
        external
        onlyRole(COOPERATIVE_ADMIN_ROLE)
    {
        if (!members[member].active) {
            revert MemberNotActive();
        }

        if (redistributeTo == address(0)) {
            revert ZeroAddress();
        }

        if (redistributeTo == member) {
            revert InvalidRebalanceAddress();
        }

        if (!members[redistributeTo].active) {
            revert MemberNotActive();
        }

        if (totalActiveShares == members[member].share) {
            revert CannotRemoveLastMember();
        }

        uint256 removedShare = members[member].share;

        members[redistributeTo].share += removedShare;

        members[member].share = 0;
        members[member].active = false;

        // Total remains 10,000.
        emit MemberRemoved(member, removedShare);

        emit SharesUpdated(
            redistributeTo,
            members[redistributeTo].share - removedShare,
            members[redistributeTo].share
        );

        _requireFixedTotal();
    }

    /// @notice Update multiple member shares atomically.
    /// @dev The supplied new shares must sum to exactly 10,000.
    ///      Every address must currently be an active member.
    function updateShares(address[] calldata memberAccounts, uint256[] calldata newShares)
        external
        onlyRole(COOPERATIVE_ADMIN_ROLE)
    {
        if (memberAccounts.length == 0) {
            revert InvalidSharesArray();
        }

        if (memberAccounts.length != newShares.length) {
            revert InvalidSharesArray();
        }

        uint256 newTotal;

        for (uint256 i = 0; i < memberAccounts.length; i++) {
            address member = memberAccounts[i];

            if (!members[member].active) {
                revert MemberNotActive();
            }

            if (newShares[i] == 0) {
                revert InvalidShare();
            }

            // Prevent duplicate addresses from corrupting the share total.
            for (uint256 j = 0; j < i; j++) {
                if (memberAccounts[j] == member) {
                    revert DuplicateMember();
                }
            }

            newTotal += newShares[i];
        }

        if (newTotal != TOTAL_SHARES) {
            revert SharesMustEqualTotal();
        }

        for (uint256 i = 0; i < memberAccounts.length; i++) {
            address member = memberAccounts[i];

            uint256 oldShare = members[member].share;
            uint256 newShare = newShares[i];

            members[member].share = newShare;

            emit SharesUpdated(member, oldShare, newShare);
        }

        totalActiveShares = newTotal;

        _requireFixedTotal();
    }

    // =============================================================
    //                       PAYMENTS
    // =============================================================

    /// @notice Receive buyer payment and distribute it according to
    ///         the current active member shares.
    function deposit() external payable {
        if (msg.value == 0) {
            return;
        }

        _distribute(msg.sender, msg.value);
    }

    /// @notice Allows buyers to send ETH directly to the treasury.
    receive() external payable {
        if (msg.value > 0) {
            _distribute(msg.sender, msg.value);
        }
    }

    /// @dev Credits member balances but does not send ETH to members.
    ///      This implements the pull-payment pattern.
    function _distribute(address payer, uint256 amount) internal {
        _requireFixedTotal();

        totalReceived += amount;

        uint256 distributableAmount = amount + carriedRemainder;

        uint256 distributedAmount;

        uint256 length = memberList.length;

        for (uint256 i = 0; i < length; i++) {
            address memberAddress = memberList[i];

            if (!members[memberAddress].active) {
                continue;
            }

            uint256 memberShare = members[memberAddress].share;

            uint256 memberAmount = (distributableAmount * memberShare) / TOTAL_SHARES;

            if (memberAmount > 0) {
                pendingWithdrawals[memberAddress] += memberAmount;
                distributedAmount += memberAmount;
            }
        }

        carriedRemainder = distributableAmount - distributedAmount;

        totalDistributed += distributedAmount;

        emit PaymentReceived(payer, amount);

        emit PaymentDistributed(amount, distributableAmount, distributedAmount, carriedRemainder);
    }

    // =============================================================
    //                       WITHDRAWALS
    // =============================================================

    /// @notice Withdraw the caller's accumulated balance.
    /// @dev Balance is set to zero before the external call.
    function withdraw() external nonReentrant {
        uint256 amount = pendingWithdrawals[msg.sender];

        if (amount == 0) {
            revert NothingToWithdraw();
        }

        // Checks-effects-interactions.
        pendingWithdrawals[msg.sender] = 0;

        (bool success,) = payable(msg.sender).call{ value: amount }("");

        if (!success) {
            // Restore balance if the transfer fails.
            pendingWithdrawals[msg.sender] = amount;
            revert TransferFailed();
        }

        emit Withdrawal(msg.sender, amount);
    }

    // =============================================================
    //                         VIEWS
    // =============================================================

    /// @notice Returns member status and current share.
    function getMember(address member) external view returns (uint256 share, bool active) {
        Member memory m = members[member];

        return (m.share, m.active);
    }

    /// @notice Returns the number of addresses ever registered.
    function memberCount() external view returns (uint256) {
        return memberList.length;
    }

    /// @notice Returns an address from the member registry.
    function memberAt(uint256 index) external view returns (address) {
        return memberList[index];
    }

    /// @notice Returns the caller's withdrawable balance.
    function myWithdrawableBalance() external view returns (uint256) {
        return pendingWithdrawals[msg.sender];
    }

    /// @notice Returns the ETH balance held by the treasury.
    function treasuryBalance() external view returns (uint256) {
        return address(this).balance;
    }

    // =============================================================
    //                         INTERNALS
    // =============================================================

    function _requireFixedTotal() internal view {
        if (totalActiveShares != TOTAL_SHARES) {
            revert SharesMustEqualTotal();
        }
    }
}
