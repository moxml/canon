# Support Policy

canon is maintained by Ribose Inc. Support follows the same
current-`0.3.x`-line policy as security fixes.

## Supported versions

| Version           | Supported |
|-------------------|-----------|
| 0.3.143 and later | Yes       |
| Earlier versions  | No        |

Fixes ship in the next patch of the current `0.3.x` line.

## Getting help

- Bug reports and feature requests: open an issue at
  <https://github.com/moxml/canon/issues>.
- Security vulnerabilities: do not open a public issue; follow the
  private reporting process in [SECURITY.md](SECURITY.md).
- Documentation: <https://moxml.org/canon/> and
  <https://github.com/moxml/canon/tree/main/docs>.

## Release and supply-chain policy

- Releases and signing preimages: `docs/_references/supply-chain.adoc`
  and `docs/_references/data-integrity-proofs.adoc`.
- Third-party license notices: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Release SBOMs and provenance attestations: the `supply-chain` GitHub
  Actions workflow attaches `sbom.cdx.json` to each GitHub release and
  attests the release gem and SBOM with GitHub OIDC.
