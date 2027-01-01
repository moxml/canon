# frozen_string_literal: true

require "spec_helper"

RSpec.describe Canon::Package::ZipWriter do
  it "writes deterministic archives independent of entry order" do
    first = described_class.build([
                                    ["b.txt", "beta"],
                                    ["a.txt", "alpha"],
                                  ])
    second = described_class.build([
                                     ["a.txt", "alpha"],
                                     ["b.txt", "beta"],
                                   ])
    expect(first).to eq(second)
    zip = Canon::Package::Zip.parse(first)
    expect(zip.entries.map(&:name)).to eq(["a.txt", "b.txt"])
    expect(zip.read("a.txt")).to eq("alpha")
    expect(zip.read("b.txt")).to eq("beta")
    expect(zip.entries.map(&:compression_method)).to eq([8, 8])
  end

  it "supports stored entries and accepts a hash of parts" do
    bytes = described_class.build({ "mimetype" => "text/plain" },
                                  compress: false)
    zip = Canon::Package::Zip.parse(bytes)
    entry = zip.entries.first
    expect(entry.compression_method).to eq(0)
    expect(zip.read("mimetype")).to eq("text/plain")
  end

  it "refuses unsafe, duplicate and non-UTF-8 entry names" do
    expect { described_class.build([["../escape", "x"]]) }
      .to raise_error(Canon::Package::UnsafeEntryError)
    expect { described_class.build([["/absolute", "x"]]) }
      .to raise_error(Canon::Package::UnsafeEntryError)
    expect { described_class.build([["a\\b", "x"]]) }
      .to raise_error(Canon::Package::UnsafeEntryError)
    expect { described_class.build([["a\0b", "x"]]) }
      .to raise_error(Canon::Package::UnsafeEntryError)
    expect { described_class.build([["a", "1"], ["a", "2"]]) }
      .to raise_error(Canon::Package::MalformedPackageError, /duplicate/)
    expect { described_class.build([["\xFF".b, "x"]]) }
      .to raise_error(Canon::Package::UnsupportedZipFeatureError)
  end
end
