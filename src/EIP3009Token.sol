// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title EIP3009Token
/// @notice Minimal ERC-20 token jismein EIP-3009 "Transfer With Authorization" hai:
///         token holder off-chain EIP-712 signature se transfer authorize karta hai,
///         aur koi bhi (relayer) us signature ko on-chain submit karke transfer
///         execute kar sakta hai. Holder ko gas ke liye ETH ki zaroorat nahi parti —
///         yehi mechanism USDC jaise stablecoins mein gasless payments ke liye hai.
/// @dev Authorization ek random bytes32 nonce se pehchani jati hai (sequential nonce
///      nahi), validAfter/validBefore time window deta hai, aur
///      authorizationState replay rokta hai.
contract EIP3009Token {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/
    error EIP3009Token__ZeroAddress();
    error EIP3009Token__InsufficientBalance();
    error EIP3009Token__InsufficientAllowance();
    error EIP3009Token__InvalidSignature();
    error EIP3009Token__InvalidSignatureLength();
    error EIP3009Token__AuthorizationAlreadyUsed();
    error EIP3009Token__AuthorizationNotYetValid();
    error EIP3009Token__AuthorizationExpired();
    error EIP3009Token__CallerMustBePayee();

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event AuthorizationUsed(address indexed authorizer, bytes32 indexed nonce);
    event AuthorizationCanceled(address indexed authorizer, bytes32 indexed nonce);

    /*//////////////////////////////////////////////////////////////
                            STATE VARIABLES
    //////////////////////////////////////////////////////////////*/
    string public constant name = "Saylani USD";
    string public constant symbol = "sUSD";
    uint8 public constant decimals = 18;
    string public constant version = "1"; // EIP-712 domain version

    uint256 public totalSupply;
    mapping(address account => uint256 balance) public balanceOf;
    mapping(address owner => mapping(address spender => uint256 amount)) public allowance;

    /// @notice EIP-3009: true matlab ye (authorizer, nonce) authorization use ya
    ///         cancel ho chuki hai, dobara nahi chalegi.
    mapping(address authorizer => mapping(bytes32 nonce => bool used)) public authorizationState;

    bytes32 public constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 public constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 public constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 public constant CANCEL_AUTHORIZATION_TYPEHASH =
        keccak256("CancelAuthorization(address authorizer,bytes32 nonce)");

    /// @param _initialSupply Poori supply deployer ko mint hoti hai (demo token hai).
    constructor(uint256 _initialSupply) {
        totalSupply = _initialSupply;
        balanceOf[msg.sender] = _initialSupply;
        emit Transfer(address(0), msg.sender, _initialSupply);
    }

    /*//////////////////////////////////////////////////////////////
                              ERC-20 CORE
    //////////////////////////////////////////////////////////////*/
    function transfer(address _to, uint256 _value) external returns (bool) {
        _transfer(msg.sender, _to, _value);
        return true;
    }

    function approve(address _spender, uint256 _value) external returns (bool) {
        if (_spender == address(0)) revert EIP3009Token__ZeroAddress();
        allowance[msg.sender][_spender] = _value;
        emit Approval(msg.sender, _spender, _value);
        return true;
    }

    function transferFrom(address _from, address _to, uint256 _value) external returns (bool) {
        uint256 allowed = allowance[_from][msg.sender];
        if (allowed < _value) revert EIP3009Token__InsufficientAllowance();
        if (allowed != type(uint256).max) {
            allowance[_from][msg.sender] = allowed - _value;
        }
        _transfer(_from, _to, _value);
        return true;
    }

    function _transfer(address _from, address _to, uint256 _value) internal {
        if (_to == address(0)) revert EIP3009Token__ZeroAddress();
        if (balanceOf[_from] < _value) revert EIP3009Token__InsufficientBalance();
        balanceOf[_from] -= _value;
        balanceOf[_to] += _value;
        emit Transfer(_from, _to, _value);
    }

    /*//////////////////////////////////////////////////////////////
                            EIP-712 DOMAIN
    //////////////////////////////////////////////////////////////*/

    /// @notice EIP-712 domain separator (name, version, chainId, ye contract).
    /// @dev Fresh compute hota hai taake fork par purani authorizations invalid ho jayein.
    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256(bytes(name)), keccak256(bytes(version)), block.chainid, address(this))
        );
    }

    /// @notice TransferWithAuthorization ka final EIP-712 digest (jo sign hota hai).
    function hashTransferWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(TRANSFER_WITH_AUTHORIZATION_TYPEHASH, _from, _to, _value, _validAfter, _validBefore, _nonce)
        );
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
    }

    /// @notice ReceiveWithAuthorization ka final EIP-712 digest.
    function hashReceiveWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce
    ) public view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(RECEIVE_WITH_AUTHORIZATION_TYPEHASH, _from, _to, _value, _validAfter, _validBefore, _nonce)
        );
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
    }

    /// @notice CancelAuthorization ka final EIP-712 digest.
    function hashCancelAuthorization(address _authorizer, bytes32 _nonce) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(CANCEL_AUTHORIZATION_TYPEHASH, _authorizer, _nonce));
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
    }

    /*//////////////////////////////////////////////////////////////
                         EIP-3009: TRANSFER
    //////////////////////////////////////////////////////////////*/

    /// @notice Signed authorization se transfer execute karta hai. Koi bhi submit
    ///         kar sakta hai (relayer gas deta hai, paisay _from se _to ko jate hain).
    function transferWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    ) external {
        bytes32 digest = hashTransferWithAuthorization(_from, _to, _value, _validAfter, _validBefore, _nonce);
        _requireValidAuthorization(_from, _validAfter, _validBefore, _nonce, digest, _v, _r, _s);
        authorizationState[_from][_nonce] = true;
        emit AuthorizationUsed(_from, _nonce);
        _transfer(_from, _to, _value);
    }

    /// @notice transferWithAuthorization ka bytes-signature wala version (EIP-3009 dono deta hai).
    function transferWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce,
        bytes memory _signature
    ) external {
        (uint8 v, bytes32 r, bytes32 s) = _splitSignature(_signature);
        bytes32 digest = hashTransferWithAuthorization(_from, _to, _value, _validAfter, _validBefore, _nonce);
        _requireValidAuthorization(_from, _validAfter, _validBefore, _nonce, digest, v, r, s);
        authorizationState[_from][_nonce] = true;
        emit AuthorizationUsed(_from, _nonce);
        _transfer(_from, _to, _value);
    }

    /*//////////////////////////////////////////////////////////////
                         EIP-3009: RECEIVE
    //////////////////////////////////////////////////////////////*/

    /// @notice transferWithAuthorization jaisa, lekin sirf payee (_to) khud submit
    ///         kar sakta hai. Is se front-running rukti hai: koi teesra banda
    ///         signature utha kar pehle execute nahi kar sakta, kyunke paisay
    ///         milne wale ko khud call karni hai.
    function receiveWithAuthorization(
        address _from,
        address _to,
        uint256 _value,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    ) external {
        if (msg.sender != _to) revert EIP3009Token__CallerMustBePayee();
        bytes32 digest = hashReceiveWithAuthorization(_from, _to, _value, _validAfter, _validBefore, _nonce);
        _requireValidAuthorization(_from, _validAfter, _validBefore, _nonce, digest, _v, _r, _s);
        authorizationState[_from][_nonce] = true;
        emit AuthorizationUsed(_from, _nonce);
        _transfer(_from, _to, _value);
    }

    /*//////////////////////////////////////////////////////////////
                         EIP-3009: CANCEL
    //////////////////////////////////////////////////////////////*/

    /// @notice Ek unused authorization ko cancel karta hai taake wo kabhi execute
    ///         na ho sake. Cancel bhi authorizer ke signature se hota hai.
    function cancelAuthorization(address _authorizer, bytes32 _nonce, uint8 _v, bytes32 _r, bytes32 _s) external {
        if (authorizationState[_authorizer][_nonce]) {
            revert EIP3009Token__AuthorizationAlreadyUsed();
        }
        address signer = ecrecover(hashCancelAuthorization(_authorizer, _nonce), _v, _r, _s);
        if (signer != _authorizer) revert EIP3009Token__InvalidSignature();
        authorizationState[_authorizer][_nonce] = true;
        emit AuthorizationCanceled(_authorizer, _nonce);
    }

    /*//////////////////////////////////////////////////////////////
                              INTERNALS
    //////////////////////////////////////////////////////////////*/

    /// @dev Time window, replay aur signature — teeno checks ek jagah.
    function _requireValidAuthorization(
        address _from,
        uint256 _validAfter,
        uint256 _validBefore,
        bytes32 _nonce,
        bytes32 _digest,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    ) internal view {
        if (block.timestamp <= _validAfter) revert EIP3009Token__AuthorizationNotYetValid();
        if (block.timestamp >= _validBefore) revert EIP3009Token__AuthorizationExpired();
        if (authorizationState[_from][_nonce]) revert EIP3009Token__AuthorizationAlreadyUsed();
        if (ecrecover(_digest, _v, _r, _s) != _from) revert EIP3009Token__InvalidSignature();
    }

    function _splitSignature(bytes memory _signature) internal pure returns (uint8 v, bytes32 r, bytes32 s) {
        if (_signature.length != 65) revert EIP3009Token__InvalidSignatureLength();
        assembly {
            r := mload(add(_signature, 32))
            s := mload(add(_signature, 64))
            v := byte(0, mload(add(_signature, 96)))
        }
    }
}
