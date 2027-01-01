# frozen_string_literal: true

module Canon
  module Cborld
    # Snapshot of the published CBOR-LD Registry
    # (`https://json-ld.github.io/cborld-registry/`, source repository
    # `https://github.com/json-ld/cborld-registry`, commit
    # `c7ece75bae6ef40c23e19ce111b5c51f3cf38950`, 2026-07-30).
    #
    # Each entry is the parsed `tables/<id>.yml` document verbatim. The
    # published entries use the registry's `mode` / `compressionTable`
    # schema (integer code => value); {RegistryEntry} normalizes that
    # schema into the specification's `typeTables` (value => integer)
    # and `processingModel` shape. The raw YAML files are vendored in
    # `spec/fixtures/cborld/registry/` and a spec checks this snapshot
    # matches them byte-for-byte.
    module PublishedRegistry
      ENTRIES = {
        0 => {
          "domain" => "Uncompressed CBOR-LD",
          "contact" => "W3C JSON-LD Working Group",
          "mode" => "default",
          "provisional" => false,
        },
        1 => {
          "domain" => "Compressed CBOR-LD",
          "contact" => "W3C JSON-LD Working Group",
          "mode" => "default",
          "provisional" => false,
        },
        100 => {
          "domain" => "Verifiable Credential Barcodes Examples",
          "contact" => "W3C Verifiable Credentials Working Group",
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                32768 => "https://www.w3.org/ns/credentials/v2",
                32769 => "https://w3id.org/vc-barcodes/v1",
                32770 => "https://w3id.org/utopia/v2",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => {
                1 => "ecdsa-rdfc-2019",
                2 => "ecdsa-sd-2023",
                3 => "eddsa-rdfc-2022",
                4 => "ecdsa-xi-2023",
              },
            },
          ],
        },
        10001 => {
          "domain" => "Provisional California DMV Test Credentials",
          "contact" => ["wes-smith", "msporny", "dlongley", "davidlehn"],
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                1 => "https://www.w3.org/ns/credentials/v2",
                2 => "https://w3id.org/vc-barcodes/v1",
                3 => "https://w3id.org/vc-dpp/v1rc1",
                4 => "https://w3id.org/vdl/v1",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => { 1 => "ecdsa-rdfc-2019" },
            },
            {
              "type" => "url",
              "table" => {
                1 => "did:key:zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee",
                2 => "did:key:zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee#" \
                     "zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee",
                3 => "https://dmv.ca.gov/statuses/12345/status-lists",
              },
            },
          ],
        },
        10002 => {
          "domain" => "Provisional First Responder Credentials",
          "contact" => ["wes-smith", "msporny", "dlongley", "davidlehn"],
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                1 => "https://www.w3.org/ns/credentials/v2",
                2 => "https://w3id.org/vc-barcodes/v1",
                3 => "https://w3id.org/first-responder/sap/v1rc1",
                4 => "https://w3id.org/first-responder/v1",
                5 => "https://w3id.org/first-responder/v2rc1",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => { 1 => "ecdsa-rdfc-2019" },
            },
            {
              "type" => "url",
              "table" => {
                1 => "did:key:zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee",
                2 => "did:key:zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee#" \
                     "zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee",
                3 => "https://dmv.ca.gov/statuses/12345/status-lists",
              },
            },
          ],
        },
        10003 => {
          "domain" => "California Instant Identity credentials",
          "contact" => ["wes-smith", "msporny", "dlongley", "davidlehn"],
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                1 => "https://www.w3.org/ns/credentials/v2",
                2 => "https://w3id.org/vdl/v1",
                3 => "https://w3id.org/vdl/aamva/v1",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => { 1 => "ecdsa-rdfc-2019" },
            },
          ],
        },
        31000000 => {
          "domain" => "California DMV Physical Identification Documents",
          "contact" => ["wes-smith", "msporny", "dlongley", "davidlehn"],
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                1 => "https://www.w3.org/ns/credentials/v2",
                2 => "https://w3id.org/vc-barcodes/v1",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => { 1 => "ecdsa-xi-2023" },
            },
            {
              "type" => "url",
              "table" => {
                1 => "did:web:credentials.dmv.ca.gov",
                2 => "https://api.credentials.dmv.ca.gov/status/dlid/1/status-lists",
                3 => "https://api.credentials.dmv.ca.gov/status/dlid/2/status-lists",
                4 => "https://api.credentials.dmv.ca.gov/status/dlid/3/status-lists",
                5 => "did:web:credentials.dmv.ca.gov#vm-vcb-1",
                6 => "did:web:credentials.dmv.ca.gov#vm-vcb-2",
                7 => "did:web:credentials.dmv.ca.gov#vm-vcb-3",
                8 => "did:web:credentials.dmv.ca.gov#vm-vcb-4",
                9 => "did:web:credentials.dmv.ca.gov#vm-vcb-5",
                10 => "did:web:credentials.dmv.ca.gov#vm-vcb-6",
                11 => "did:web:credentials.dmv.ca.gov#vm-vcb-7",
                12 => "did:web:credentials.dmv.ca.gov#vm-vcb-8",
                13 => "did:web:credentials.dmv.ca.gov#vm-vcb-9",
                14 => "did:web:credentials.dmv.ca.gov#vm-vcb-10",
                15 => "did:web:credentials.dmv.ca.gov#vm-vcb-11",
                16 => "did:web:credentials.dmv.ca.gov#vm-vcb-12",
                17 => "did:web:credentials.dmv.ca.gov#vm-vcb-13",
                18 => "did:web:credentials.dmv.ca.gov#vm-vcb-14",
                19 => "did:web:credentials.dmv.ca.gov#vm-vcb-15",
                20 => "did:web:uat-credentials.dmv.ca.gov",
                21 => "https://api.uat-credentials.dmv.ca.gov/status/dlid/1/status-lists",
                22 => "did:web:uat-credentials.dmv.ca.gov#vm-vcb-1",
                23 => "did:web:uat-credentials.dmv.ca.gov#vm-vcb-2",
                24 => "did:web:uat-credentials.dmv.ca.gov#vm-vcb-3",
                25 => "did:web:uat-credentials.dmv.ca.gov#vm-vcb-4",
                26 => "did:web:uat-credentials.dmv.ca.gov#vm-vcb-5",
                27 => "https://api.uat-credentials.dmv.ca.gov/status/dlid/2/status-lists",
                28 => "https://api.uat-credentials.dmv.ca.gov/status/dlid/3/status-lists",
              },
            },
          ],
        },
        31000001 => {
          "domain" => "California DMV Disabled Person Parking Placards",
          "contact" => ["wes-smith", "msporny", "dlongley", "davidlehn"],
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                1 => "https://www.w3.org/ns/credentials/v2",
                2 => "https://w3id.org/vc-barcodes/v1",
                3 => "https://w3id.org/vc-dpp/v1rc1",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => { 1 => "ecdsa-rdfc-2019" },
            },
            {
              "type" => "url",
              "table" => {
                1 => "did:web:credentials.dmv.ca.gov",
                2 => "https://api.credentials.dmv.ca.gov/status/dpp-placard/1/status-lists",
                3 => "https://api.credentials.dmv.ca.gov/status/dpp-placard/2/status-lists",
                4 => "https://api.credentials.dmv.ca.gov/status/dpp-placard/3/status-lists",
                5 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-1",
                6 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-2",
                7 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-3",
                8 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-4",
                9 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-5",
                10 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-6",
                11 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-7",
                12 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-8",
                13 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-9",
                14 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-10",
                15 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-11",
                16 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-12",
                17 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-13",
                18 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-14",
                19 => "did:web:credentials.dmv.ca.gov#vm-dpp-placard-15",
                20 => "did:web:uat-credentials.dmv.ca.gov",
                21 => "https://api.uat-credentials.dmv.ca.gov/status/dpp-placard/1/status-lists",
                22 => "did:web:uat-credentials.dmv.ca.gov#vm-dpp-placard-1",
                23 => "did:web:uat-credentials.dmv.ca.gov#vm-dpp-placard-2",
                24 => "did:web:uat-credentials.dmv.ca.gov#vm-dpp-placard-3",
                25 => "did:web:uat-credentials.dmv.ca.gov#vm-dpp-placard-4",
                26 => "did:web:uat-credentials.dmv.ca.gov#vm-dpp-placard-5",
                27 => "https://api.uat-credentials.dmv.ca.gov/status/dpp-placard/2/status-lists",
                28 => "https://api.uat-credentials.dmv.ca.gov/status/dpp-placard/3/status-lists",
              },
            },
          ],
        },
        32000000 => {
          "domain" => "Utopia Demo Verifiable Credentials",
          "contact" => ["wes-smith", "msporny", "dlongley", "davidlehn"],
          "mode" => "default",
          "provisional" => true,
          "compressionTable" => [
            {
              "type" => "context",
              "table" => {
                1 => "https://www.w3.org/ns/credentials/v2",
                2 => "https://w3id.org/vc-barcodes/v1",
                3 => "https://w3id.org/vdl/v1",
                4 => "https://w3id.org/vdl/aamva/v1",
              },
            },
            {
              "type" => "https://w3id.org/security#cryptosuiteString",
              "table" => {
                1 => "ecdsa-xi-2023",
                2 => "ecdsa-rdfc-2019",
              },
            },
            {
              "type" => "url",
              "table" => {
                1 => "https://dmv.utopia.example/statuses/12345/status-lists",
                2 => "did:key:zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee",
                3 => "did:key:zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee#" \
                     "zDnaeW9VZZs7NH1ykvS5EMFmdodu2wj4dPcrV3DzTAadrXJee",
              },
            },
          ],
        },
      }.freeze
    end
  end
end
