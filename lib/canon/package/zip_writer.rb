# frozen_string_literal: true

require "zlib"

module Canon
  module Package
    # Minimal pure-Ruby deterministic ZIP writer (stdlib zlib only) for
    # document package output (moxml/canon#533). Entries are sorted by
    # path byte order, timestamps are fixed (1980-01-01 00:00:00) and
    # entries are deflated with zlib's deterministic deflate settings,
    # so identical parts always produce identical archive bytes.
    module ZipWriter
      LOCAL_SIGNATURE = 0x04034b50
      CENTRAL_SIGNATURE = 0x02014b50
      EOCD_SIGNATURE = 0x06054b50

      STORED = 0
      DEFLATED = 8
      UTF8_FLAG = 0x0800

      VERSION_NEEDED = 45
      DOS_TIME = 0
      DOS_DATE = 0x0021

      SENTINEL_32 = 0xFFFFFFFF

      module_function

      # Builds a ZIP archive from parts.
      #
      # @param entries [Array<Array(String, String)>, Hash{String => String}]
      #   part path and uncompressed bytes pairs (or a Hash)
      # @param compress [Boolean] deflate entries (default) or store them
      # @return [String] the ZIP archive bytes
      def build(entries, compress: true)
        pairs = normalize_entries(entries).sort_by { |name, _| name.b }
        validate_unique_names!(pairs)
        out = +"".b
        central = +"".b
        pairs.each do |name, data|
          append_entry(out, central, name, data, compress)
        end
        append_end_records(out, central, pairs.length)
        out
      end

      def normalize_entries(entries)
        list = entries.is_a?(Hash) ? entries.to_a : Array(entries)
        list.map do |name, data|
          [name.to_s, data.to_s.b]
        end
      end

      def validate_unique_names!(pairs)
        seen = {}
        pairs.each do |pair|
          name = pair.first
          validate_name!(name)
          if seen[name]
            raise MalformedPackageError,
                  "duplicate ZIP entry name: #{name.inspect}"
          end

          seen[name] = true
        end
      end

      def validate_name!(name)
        if name.empty? || name.start_with?("/") ||
            name.include?("\\") || name.include?("\0") ||
            name.split("/").any?("..")
          raise UnsafeEntryError, "unsafe ZIP entry name: #{name.inspect}"
        end

        utf8 = name.dup.force_encoding(Encoding::UTF_8)
        return if utf8.valid_encoding?

        raise UnsupportedZipFeatureError,
              "ZIP entry name is not valid UTF-8: #{name.inspect}"
      end

      def append_entry(out, central, name, data, compress)
        method = compress ? DEFLATED : STORED
        payload = method == DEFLATED ? deflate(data) : data
        crc = Zlib.crc32(data)
        size = data.bytesize
        compressed_size = payload.bytesize
        if size >= SENTINEL_32 || compressed_size >= SENTINEL_32 ||
            out.bytesize >= SENTINEL_32
          raise PackageError, "ZIP archive exceeds 32-bit size limits"
        end

        local_offset = out.bytesize
        name_bytes = name.b
        out << [LOCAL_SIGNATURE, VERSION_NEEDED, UTF8_FLAG, method,
                DOS_TIME, DOS_DATE, crc, compressed_size, size,
                name_bytes.bytesize, 0].pack("VvvvvvVVVvv")
        out << name_bytes << payload
        central << [CENTRAL_SIGNATURE, VERSION_NEEDED, VERSION_NEEDED,
                    UTF8_FLAG, method, DOS_TIME, DOS_DATE, crc,
                    compressed_size, size, name_bytes.bytesize, 0, 0, 0, 0,
                    0, local_offset].pack("VvvvvvvVVVvvvvvVV")
        central << name_bytes
      end

      def deflate(data)
        deflater = Zlib::Deflate.new(Zlib::BEST_COMPRESSION,
                                     -Zlib::MAX_WBITS)
        deflater.deflate(data, Zlib::FINISH)
      ensure
        deflater&.close
      end

      def append_end_records(out, central, count)
        if count > 0xFFFF || central.bytesize >= SENTINEL_32
          raise PackageError, "ZIP archive exceeds 32-bit size limits"
        end

        cd_offset = out.bytesize
        out << central
        out << [EOCD_SIGNATURE, 0, 0, count, count, central.bytesize,
                cd_offset, 0].pack("VvvvvVVv")
      end
    end
  end
end
