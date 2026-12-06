# Common-password blocklist

`common.sha256` contains sorted SHA-256 hashes from the NCSC common-password list. Only entries within Parcelio’s 15–72 character password limit are included.

Parcelio checks new and changed passwords locally. Existing passwords are not rejected retroactively.

Source snapshot: [SecLists at `081acf4`](https://github.com/danielmiessler/SecLists/blob/081acf4308a0822a92d90fbb044f8393985f00ee/Passwords/Common-Credentials/100k-most-used-passwords-NCSC.txt)

Source SHA-256: `c2e5696882c603b76bb67a47ee970897e5a76fc4c3f5547abe3d0ca340c576e0`

See [LICENSE](LICENSE) for the bundled list’s license.
