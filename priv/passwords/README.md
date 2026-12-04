# Common-password blocklist

`common.sha256` contains sorted 32-byte SHA-256 digests of lowercased entries from the NCSC common-password list whose lengths meet Parcelio’s 15–72 character bounds. The verifier checks new and changed passwords locally. Existing passwords continue to work.

The source file’s SHA-256 is `c2e5696882c603b76bb67a47ee970897e5a76fc4c3f5547abe3d0ca340c576e0`. [Pinned SecLists snapshot](https://github.com/danielmiessler/SecLists/blob/081acf4308a0822a92d90fbb044f8393985f00ee/Passwords/Common-Credentials/100k-most-used-passwords-NCSC.txt) · [License](LICENSE)
