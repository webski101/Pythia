// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

/// @notice The subset of PoidhV3 (0xE731dFadBFf20542E10D09D26Fc71445C70d4232, Ethereum mainnet) that Pythia uses.
///         Written from the Sourcify-verified source (full match). Getter shapes match the public `bounties` / `claims` arrays.
interface IPoidhV3 {
    function bounties(uint256 id)
        external
        view
        returns (
            uint256 id_,
            address issuer,
            string memory name,
            string memory description,
            uint256 amount,
            address claimer,
            uint256 createdAt,
            uint256 claimId
        );

    function claims(uint256 id)
        external
        view
        returns (
            uint256 id_,
            address issuer,
            uint256 bountyId,
            address bountyIssuer,
            string memory name,
            string memory description,
            uint256 createdAt,
            bool accepted
        );

    function bountyCounter() external view returns (uint256);
    function claimCounter() external view returns (uint256);
    function userClaims(address user, uint256 index) external view returns (uint256);
    function pendingWithdrawals(address account) external view returns (uint256);
    function bountyCurrentVotingClaim(uint256 bountyId) external view returns (uint256);
    function everHadExternalContributor(uint256 bountyId) external view returns (bool);
    function poidhNft() external view returns (address);
    function MIN_BOUNTY_AMOUNT() external view returns (uint256);

    function createSoloBounty(string calldata name, string calldata description) external payable;
    function createClaim(uint256 bountyId, string calldata name, string calldata description, string calldata uri) external;
    function acceptClaim(uint256 bountyId, uint256 claimId) external;
    function cancelSoloBounty(uint256 bountyId) external;
    function withdraw() external;
}
