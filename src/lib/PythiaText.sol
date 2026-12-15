// SPDX-License-Identifier: CC0-1.0
pragma solidity 0.8.28;

/// @title PythiaText
/// @notice Pure byte helpers for Pythia: parse "ask chatevm:" bounty names, cut prompts to whole words,
///         sanitize model output to valid UTF-8, and draw the claim card (a small SVG terminal) as a data: URI.
///         Every function is pure: nothing here can move value.
library PythiaText {
    bytes12 internal constant PREFIX = "ask chatevm:";

    // ------------------------------------------------------------------ parsing

    function isSpace(bytes1 c) internal pure returns (bool) {
        return c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d;
    }

    /// @notice If `name` starts with "ask chatevm:" (any case, leading whitespace ignored), return the rest, trimmed.
    function parse(bytes memory name) internal pure returns (bool ok, bytes memory prompt) {
        uint256 s;
        uint256 e = name.length;
        while (s < e && isSpace(name[s])) s++;
        if (e - s < 12) return (false, "");
        for (uint256 i; i < 12; i++) {
            bytes1 c = name[s + i];
            if (c >= 0x41 && c <= 0x5a) c = bytes1(uint8(c) | 0x20); // A-Z -> a-z
            if (c != PREFIX[i]) return (false, "");
        }
        s += 12;
        while (s < e && isSpace(name[s])) s++;
        while (e > s && isSpace(name[e - 1])) e--;
        if (s == e) return (false, "");
        return (true, slice(name, s, e));
    }

    function wordCount(bytes memory p) internal pure returns (uint256 n) {
        bool inWord;
        for (uint256 i; i < p.length; i++) {
            if (isSpace(p[i])) inWord = false;
            else if (!inWord) { inWord = true; n++; }
        }
    }

    /// @notice The prompt up to the end of its `n`-th word (original spacing kept). `p` must be trimmed.
    function firstWords(bytes memory p, uint256 n) internal pure returns (bytes memory) {
        uint256 seen;
        bool inWord;
        for (uint256 i; i < p.length; i++) {
            if (isSpace(p[i])) {
                if (inWord && seen == n) return slice(p, 0, i);
                inWord = false;
            } else if (!inWord) {
                inWord = true;
                seen++;
            }
        }
        return p;
    }

    function slice(bytes memory b, uint256 s, uint256 e) internal pure returns (bytes memory out) {
        out = new bytes(e - s);
        assembly { mcopy(add(out, 32), add(add(b, 32), s), sub(e, s)) }
    }

    // ------------------------------------------------------------------ sanitizing

    /// @notice Same length as `b`; control bytes become ' ', bytes that are not part of a well-formed UTF-8
    ///         sequence become '?'. The result is always valid UTF-8 and safe inside XML text.
    ///         The frontend applies the identical rule before comparing a replay to a stored claim.
    function clean(bytes memory b) internal pure returns (bytes memory out) {
        out = new bytes(b.length);
        uint256 i;
        while (i < b.length) {
            uint8 c = uint8(b[i]);
            if (c < 0x80) {
                out[i] = (c < 0x20 || c == 0x7f) ? bytes1(0x20) : bytes1(c);
                i++;
                continue;
            }
            uint256 n = _seqLen(b, i);
            if (n == 0) {
                out[i] = "?";
                i++;
            } else {
                for (uint256 k; k < n; k++) out[i + k] = b[i + k];
                i += n;
            }
        }
    }

    /// @dev Length of the well-formed UTF-8 sequence starting at b[i] (a lead byte >= 0x80), or 0 if ill-formed.
    function _seqLen(bytes memory b, uint256 i) private pure returns (uint256) {
        uint8 c = uint8(b[i]);
        uint256 n;
        uint8 lo = 0x80;
        uint8 hi = 0xbf;
        if (c >= 0xc2 && c <= 0xdf) n = 2;
        else if (c >= 0xe0 && c <= 0xef) {
            n = 3;
            if (c == 0xe0) lo = 0xa0;
            if (c == 0xed) hi = 0x9f;
        } else if (c >= 0xf0 && c <= 0xf4) {
            n = 4;
            if (c == 0xf0) lo = 0x90;
            if (c == 0xf4) hi = 0x8f;
        } else return 0;
        if (i + n > b.length) return 0;
        uint8 c1 = uint8(b[i + 1]);
        if (c1 < lo || c1 > hi) return 0;
        for (uint256 k = 2; k < n; k++) {
            uint8 ck = uint8(b[i + k]);
            if (ck < 0x80 || ck > 0xbf) return 0;
        }
        return n;
    }

    // ------------------------------------------------------------------ the card

    /// @notice XML-escape `src` (already clean UTF-8); if the result would exceed `maxOut` bytes, cut it at a
    ///         character boundary and end it with "...". Never returns more than `maxOut` bytes (maxOut >= 3).
    function esc(bytes memory src, uint256 maxOut) internal pure returns (bytes memory out) {
        uint256 total;
        for (uint256 i; i < src.length; i++) total += _escLen(src[i]);
        bool cut = total > maxOut;
        uint256 limit = cut ? maxOut - 3 : maxOut;
        out = new bytes(maxOut);
        uint256 o;
        uint256 j;
        while (j < src.length) {
            uint256 n = _charLen(src[j]);
            uint256 w;
            for (uint256 k; k < n && j + k < src.length; k++) w += _escLen(src[j + k]);
            if (o + w > limit) break;
            for (uint256 k; k < n && j + k < src.length; k++) o = _putEsc(out, o, src[j + k]);
            j += n;
        }
        if (cut) { out[o] = "."; out[o + 1] = "."; out[o + 2] = "."; o += 3; }
        assembly { mstore(out, o) }
    }

    function _charLen(bytes1 c) private pure returns (uint256) {
        uint8 u = uint8(c);
        if (u < 0x80) return 1;
        if (u >= 0xf0) return 4;
        if (u >= 0xe0) return 3;
        if (u >= 0xc0) return 2;
        return 1;
    }

    function _escLen(bytes1 c) private pure returns (uint256) {
        if (c == "&") return 5; // &amp;
        if (c == "<" || c == ">") return 4; // &lt; &gt;
        if (c == '"' || c == "'") return 6; // &quot; &apos;
        return 1;
    }

    function _putEsc(bytes memory out, uint256 o, bytes1 c) private pure returns (uint256) {
        bytes memory r;
        if (c == "&") r = "&amp;";
        else if (c == "<") r = "&lt;";
        else if (c == ">") r = "&gt;";
        else if (c == '"') r = "&quot;";
        else if (c == "'") r = "&apos;";
        else { out[o] = c; return o + 1; }
        for (uint256 k; k < r.length; k++) out[o + k] = r[k];
        return o + r.length;
    }

    /// @notice Split `s` into two lines: the first at most `width` bytes, broken at the last space if there is one.
    function wrap(bytes memory s, uint256 width) internal pure returns (bytes memory a, bytes memory b) {
        if (s.length <= width) return (s, "");
        uint256 cut = width;
        while (cut > 0 && s[cut] != " ") cut--;
        if (cut == 0) {
            cut = width; // no space: hard cut, but never inside a UTF-8 character
            while (cut > 0 && uint8(s[cut]) & 0xc0 == 0x80) cut--;
        }
        a = slice(s, 0, cut);
        uint256 st = cut;
        while (st < s.length && s[st] == " ") st++;
        b = slice(s, st, s.length);
    }

    uint256 internal constant LINE = 44; // characters per card line (monospace 20px in a 600px card)
    uint256 internal constant LINE_MAX = 52; // escaped bytes per line: keeps the card under 600 bytes

    /// @notice The card: black terminal, green monospace. "> prompt", the reply over two lines, and a footer.
    function card(bytes memory prompt, bytes memory reply, uint256 bountyId) internal pure returns (bytes memory) {
        (bytes memory l1, bytes memory l2) = wrap(reply, LINE);
        return bytes.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 315"><rect width="600" height="315" fill="#000"/>'
            '<g fill="#3f6" font-family="monospace" font-size="20"><text x="28" y="64">&gt; ',
            esc(prompt, LINE_MAX),
            '</text><text x="28" y="140">',
            esc(l1, LINE_MAX),
            '</text><text x="28" y="172">',
            esc(l2, LINE_MAX),
            '</text><text x="28" y="282" font-size="14" fill="#1a8f3c">chatevm x poidh \xc2\xb7 pythia \xc2\xb7 bounty #',
            bytes(toDec(bountyId)),
            "</text></g></svg>"
        );
    }

    function cardURI(bytes memory prompt, bytes memory reply, uint256 bountyId) internal pure returns (string memory) {
        return string(bytes.concat("data:image/svg+xml;base64,", base64(card(prompt, reply, bountyId))));
    }

    // ------------------------------------------------------------------ encodings

    function toDec(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint256 len;
        for (uint256 t = v; t != 0; t /= 10) len++;
        bytes memory out = new bytes(len);
        while (v != 0) { out[--len] = bytes1(uint8(48 + v % 10)); v /= 10; }
        return string(out);
    }

    function toHex(bytes32 v) internal pure returns (string memory) {
        bytes memory h = "0123456789abcdef";
        bytes memory out = new bytes(66);
        out[0] = "0";
        out[1] = "x";
        for (uint256 i; i < 32; i++) {
            uint8 b = uint8(v[i]);
            out[2 + 2 * i] = h[b >> 4];
            out[3 + 2 * i] = h[b & 15];
        }
        return string(out);
    }

    /// @notice Standard base64 with padding (RFC 4648).
    function base64(bytes memory data) internal pure returns (bytes memory result) {
        if (data.length == 0) return "";
        string memory table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        uint256 encodedLen = 4 * ((data.length + 2) / 3);
        result = new bytes(encodedLen + 32);
        assembly {
            let tablePtr := add(table, 1)
            let resultPtr := add(result, 32)
            let dataPtr := data
            let endPtr := add(dataPtr, mload(data))
            for {} lt(dataPtr, endPtr) {} {
                dataPtr := add(dataPtr, 3)
                let input := mload(dataPtr)
                mstore8(resultPtr, mload(add(tablePtr, and(shr(18, input), 0x3F))))
                resultPtr := add(resultPtr, 1)
                mstore8(resultPtr, mload(add(tablePtr, and(shr(12, input), 0x3F))))
                resultPtr := add(resultPtr, 1)
                mstore8(resultPtr, mload(add(tablePtr, and(shr(6, input), 0x3F))))
                resultPtr := add(resultPtr, 1)
                mstore8(resultPtr, mload(add(tablePtr, and(input, 0x3F))))
                resultPtr := add(resultPtr, 1)
            }
            switch mod(mload(data), 3)
            case 1 { mstore8(sub(resultPtr, 1), 0x3d) mstore8(sub(resultPtr, 2), 0x3d) }
            case 2 { mstore8(sub(resultPtr, 1), 0x3d) }
            mstore(result, encodedLen)
        }
    }
}
