# frozen_string_literal: true

require "zlib"

module Canon
  module Package
    # Minimal pure-Ruby ZIP reader (stdlib zlib only) for document
    # packages (moxml/canon#457). It parses the central directory,
    # supports stored (method 0) and deflate (method 8) entries, the
    # ZIP64 locator/record and the ZIP64 extended-information extra
    # field, and reads entry bytes in memory — it never extracts to the
    # filesystem.
    #
    # Hazard limits ({Canon::SizeLimitExceededError}, `:package_*`
    # limit types) are enforced while parsing the central directory
    # (part count, declared total uncompressed size, per-entry
    # compression ratio) and again while inflating (the actual output
    # can never exceed the declared size or the total limit). Entry
    # paths are validated against zip-slip shapes and duplicates.
    class Zip
      LOCAL_HEADER_SIGNATURE = 0x04034b50
      CENTRAL_HEADER_SIGNATURE = 0x02014b50
      EOCD_SIGNATURE = 0x06054b50
      ZIP64_EOCD_SIGNATURE = 0x06064b50
      ZIP64_LOCATOR_SIGNATURE = 0x07064b50

      STORED = 0
      DEFLATED = 8

      ENCRYPTED_FLAG = 0x0001
      UTF8_FLAG = 0x0800

      EOCD_MIN_SIZE = 22
      EOCD_MAX_COMMENT = 65_535
      ZIP64_LOCATOR_SIZE = 20
      ZIP64_EOCD_MIN_SIZE = 56
      CENTRAL_HEADER_SIZE = 46
      LOCAL_HEADER_SIZE = 30

      SENTINEL_16 = 0xFFFF
      SENTINEL_32 = 0xFFFFFFFF

      UNSAFE_SEGMENTS = [".", ".."].freeze

      INFLATE_CHUNK = 16_384

      # A central-directory entry: the part's path and the stored
      # metadata the reader needs to locate and decompress its bytes.
      class Entry
        attr_reader :name, :raw_name, :compression_method, :flags, :crc32,
                    :compressed_size, :uncompressed_size,
                    :local_header_offset

        def initialize(name:, raw_name:, compression_method:, flags:, crc32:,
                       compressed_size:, uncompressed_size:,
                       local_header_offset:)
          @name = name
          @raw_name = raw_name
          @compression_method = compression_method
          @flags = flags
          @crc32 = crc32
          @compressed_size = compressed_size
          @uncompressed_size = uncompressed_size
          @local_header_offset = local_header_offset
        end
      end

      attr_reader :entries

      # @param bytes [String] the whole ZIP archive
      # @param max_part_count [Integer] maximum number of central
      #   directory records accepted
      # @param max_uncompressed_size [Integer] maximum total declared
      #   (and actual) uncompressed bytes accepted
      # @param max_compression_ratio [Integer] maximum uncompressed to
      #   compressed ratio for entries of at least
      #   {MIN_RATIO_CHECK_SIZE} bytes
      # @return [Zip] the parsed archive
      def self.parse(bytes, max_part_count: Package::MAX_PART_COUNT,
                     max_uncompressed_size: Package::MAX_UNCOMPRESSED_SIZE,
                     max_compression_ratio: Package::MAX_COMPRESSION_RATIO)
        new(bytes, max_part_count: max_part_count,
                   max_uncompressed_size: max_uncompressed_size,
                   max_compression_ratio: max_compression_ratio)
      end

      def initialize(bytes, max_part_count:, max_uncompressed_size:,
                     max_compression_ratio:)
        @bytes = bytes.b
        @max_part_count = max_part_count
        @max_uncompressed_size = max_uncompressed_size
        @max_compression_ratio = max_compression_ratio
        @entries = read_central_directory
        @entries_by_name = build_index(@entries)
        validate_limits!
      end

      # @param name [String] the part path
      # @return [Boolean] whether the archive contains the part
      def include?(name)
        @entries_by_name.key?(name)
      end

      # @param name [String] the part path
      # @return [Entry, nil] the entry, or nil when absent
      def entry(name)
        @entries_by_name[name]
      end

      # Read and decompress one entry, verifying its CRC32 and declared
      # size. The uncompressed bytes are capped by the total-size limit
      # and by the entry's declared size, so a lying local stream can
      # never expand past the limit.
      #
      # @param entry [Entry, String] an entry or a part path
      # @return [String] the uncompressed bytes (ASCII-8BIT)
      # @raise [MalformedPackageError] truncated data, bad CRC or a
      #   size that disagrees with the central directory
      # @raise [SizeLimitExceededError] inflated output past the limit
      def read(entry)
        target = entry.is_a?(Entry) ? entry : @entries_by_name[entry]
        unless target
          missing = entry.is_a?(Entry) ? entry.name : entry
          raise MalformedPackageError, "no such entry: #{missing.inspect}"
        end

        raw = compressed_bytes(target)
        content = case target.compression_method
                  when STORED then raw
                  when DEFLATED then inflate(raw, target)
                  else
                    raise UnsupportedZipFeatureError,
                          "unsupported compression method " \
                          "#{target.compression_method} for entry " \
                          "#{target.name.inspect}"
                  end
        verify_content!(target, content)
        content
      end

      private

      def build_index(entries)
        index = {}
        entries.each do |entry|
          if index.key?(entry.name)
            raise UnsafeEntryError,
                  "duplicate entry name: #{entry.name.inspect}"
          end

          index[entry.name] = entry
        end
        index
      end

      # --- Central directory ---

      def read_central_directory
        eocd_offset, eocd = find_eocd
        count, cd_size, cd_offset = central_directory_location(eocd_offset,
                                                               eocd)
        validate_central_directory!(count, cd_size, cd_offset)
        entries = []
        position = cd_offset
        count.times do
          entry, position = read_central_entry(position)
          entries << entry unless entry.name.end_with?("/")
        end
        entries
      end

      def find_eocd
        size = @bytes.bytesize
        lowest = [size - EOCD_MIN_SIZE - EOCD_MAX_COMMENT, 0].max
        limit = size - EOCD_MIN_SIZE
        while limit >= lowest
          candidate = @bytes.rindex(eocd_signature_bytes, limit)
          break unless candidate && candidate >= lowest

          comment_length = @bytes.byteslice(candidate + 20, 2)&.unpack1("v")
          if comment_length &&
              candidate + EOCD_MIN_SIZE + comment_length == size
            return [candidate, @bytes.byteslice(candidate, EOCD_MIN_SIZE)]
          end

          limit = candidate - 1
        end
        raise MalformedPackageError,
              "not a ZIP archive (no end-of-central-directory record)"
      end

      def eocd_signature_bytes
        @eocd_signature_bytes ||= [EOCD_SIGNATURE].pack("V")
      end

      def central_directory_location(eocd_offset, eocd)
        _sig, disk, cd_disk, entries_disk, entries_total, cd_size, cd_offset,
          _comment = eocd.unpack("VvvvvVVv")
        zip64 = entries_total == SENTINEL_16 || entries_disk == SENTINEL_16 ||
          cd_size == SENTINEL_32 || cd_offset == SENTINEL_32
        return zip64_central_directory_location(eocd_offset) if zip64

        if disk != 0 || cd_disk != 0 || entries_disk != entries_total
          raise UnsupportedZipFeatureError,
                "multi-disk ZIP archives are not supported"
        end

        [entries_total, cd_size, cd_offset]
      end

      def zip64_central_directory_location(eocd_offset)
        locator_offset = eocd_offset - ZIP64_LOCATOR_SIZE
        locator = @bytes.byteslice(locator_offset, ZIP64_LOCATOR_SIZE)
        if locator.nil? || locator.bytesize != ZIP64_LOCATOR_SIZE
          raise MalformedPackageError, "missing ZIP64 end-of-central-directory " \
                                       "locator"
        end

        signature, eocd_disk, zip64_offset, total_disks = locator.unpack("VVQV")
        unless signature == ZIP64_LOCATOR_SIGNATURE
          raise MalformedPackageError, "bad ZIP64 locator signature"
        end
        if eocd_disk != 0 || total_disks != 1
          raise UnsupportedZipFeatureError,
                "multi-disk ZIP archives are not supported"
        end

        record = @bytes.byteslice(zip64_offset, ZIP64_EOCD_MIN_SIZE)
        if record.nil? || record.bytesize != ZIP64_EOCD_MIN_SIZE
          raise MalformedPackageError, "truncated ZIP64 " \
                                       "end-of-central-directory record"
        end

        sig, _size, _made, _needed, disk, cd_disk, entries_disk,
          entries_total, cd_size, cd_offset = record.unpack("VQvvVVQQQQ")
        unless sig == ZIP64_EOCD_SIGNATURE
          raise MalformedPackageError, "bad ZIP64 end-of-central-directory " \
                                       "record signature"
        end
        if disk != 0 || cd_disk != 0 || entries_disk != entries_total
          raise UnsupportedZipFeatureError,
                "multi-disk ZIP archives are not supported"
        end

        [entries_total, cd_size, cd_offset]
      end

      def validate_central_directory!(count, cd_size, cd_offset)
        if count > @max_part_count
          raise SizeLimitExceededError.new(:package_part_count, count,
                                           @max_part_count)
        end
        if cd_offset + cd_size > @bytes.bytesize
          raise MalformedPackageError,
                "central directory extends past the archive"
        end
      end

      def read_central_entry(position)
        fixed = @bytes.byteslice(position, CENTRAL_HEADER_SIZE)
        if fixed.nil? || fixed.bytesize != CENTRAL_HEADER_SIZE
          raise MalformedPackageError, "truncated central directory"
        end

        fields = fixed.unpack("VvvvvvvVVVvvvvvVV")
        signature = fields[0]
        unless signature == CENTRAL_HEADER_SIGNATURE
          raise MalformedPackageError, "bad central directory entry signature"
        end

        flags = fields[3]
        method = fields[4]
        crc = fields[7]
        csize = fields[8]
        usize = fields[9]
        name_len = fields[10]
        extra_len = fields[11]
        comment_len = fields[12]
        disk_start = fields[13]
        local_offset = fields[16]

        name_start = position + CENTRAL_HEADER_SIZE
        raw_name = slice_fixed(name_start, name_len,
                               "truncated entry name in central directory")
        extra = slice_fixed(name_start + name_len, extra_len,
                            "truncated extra field in central directory")
        usize, csize, local_offset, disk_start =
          apply_zip64_extra(extra, usize: usize, csize: csize,
                                   offset: local_offset, disk: disk_start)
        if disk_start != 0
          raise UnsupportedZipFeatureError,
                "multi-disk ZIP archives are not supported"
        end
        if flags.anybits?(ENCRYPTED_FLAG)
          raise UnsupportedZipFeatureError,
                "encrypted ZIP entries are not supported"
        end
        unless [STORED, DEFLATED].include?(method)
          raise UnsupportedZipFeatureError,
                "unsupported compression method #{method}"
        end
        name = safe_entry_name(decode_name(raw_name, flags))
        if method == STORED && csize != usize
          raise MalformedPackageError,
                "stored entry size mismatch: #{name.inspect}"
        end

        next_position = name_start + name_len + extra_len + comment_len
        entry = Entry.new(name: name, raw_name: raw_name,
                          compression_method: method,
                          flags: flags, crc32: crc,
                          compressed_size: csize, uncompressed_size: usize,
                          local_header_offset: local_offset)
        [entry, next_position]
      end

      def slice_fixed(position, length, message)
        return "".b if length.zero?

        data = @bytes.byteslice(position, length)
        if data.nil? || data.bytesize != length
          raise MalformedPackageError, message
        end

        data
      end

      def apply_zip64_extra(extra, usize:, csize:, offset:, disk:)
        needs = usize == SENTINEL_32 || csize == SENTINEL_32 ||
          offset == SENTINEL_32 || disk == SENTINEL_16
        return [usize, csize, offset, disk] unless needs

        pos = 0
        while pos + 4 <= extra.bytesize
          header_id, length = extra.byteslice(pos, 4).unpack("vv")
          field = extra.byteslice(pos + 4, length)
          if field.nil? || field.bytesize != length
            raise MalformedPackageError, "truncated ZIP64 extra field"
          end
          return apply_zip64_field(field, usize, csize, offset, disk) if header_id == 0x0001

          pos += 4 + length
        end
        raise MalformedPackageError,
              "missing ZIP64 extended information extra field"
      end

      def apply_zip64_field(field, usize, csize, offset, disk)
        pos = 0
        if usize == SENTINEL_32
          usize = read_u64(field, pos)
          pos += 8
        end
        if csize == SENTINEL_32
          csize = read_u64(field, pos)
          pos += 8
        end
        if offset == SENTINEL_32
          offset = read_u64(field, pos)
          pos += 8
        end
        if disk == SENTINEL_16
          value = field.byteslice(pos, 4)
          if value.nil? || value.bytesize != 4
            raise MalformedPackageError, "truncated ZIP64 disk field"
          end

          disk = value.unpack1("V")
        end
        [usize, csize, offset, disk]
      end

      def read_u64(field, pos)
        value = field.byteslice(pos, 8)
        if value.nil? || value.bytesize != 8
          raise MalformedPackageError, "truncated ZIP64 size field"
        end

        value.unpack1("Q")
      end

      def decode_name(raw, flags)
        bytes = raw.dup
        forced = bytes.force_encoding(Encoding::UTF_8)
        if flags.anybits?(UTF8_FLAG)
          unless forced.valid_encoding?
            raise UnsupportedZipFeatureError,
                  "entry name is not valid UTF-8"
          end
          return forced
        end
        return forced if forced.valid_encoding?

        bytes.force_encoding(Encoding::IBM437).encode(Encoding::UTF_8)
      rescue EncodingError => e
        raise UnsupportedZipFeatureError,
              "entry name is not decodable: #{e.message}"
      end

      def safe_entry_name(name)
        validate_entry_name!(name)
        name
      end

      def validate_entry_name!(name)
        if name.empty? || name.include?("\0")
          raise UnsafeEntryError, "unsafe entry name: #{name.inspect}"
        end
        if name.start_with?("/", "\\") || name.match?(/\A[A-Za-z]:/)
          raise UnsafeEntryError,
                "absolute entry path is not allowed: #{name.inspect}"
        end
        if name.include?("\\")
          raise UnsafeEntryError,
                "backslash in entry path is not allowed: #{name.inspect}"
        end
        unless name.split("/").any? { |s| UNSAFE_SEGMENTS.include?(s) || s.empty? }
          return name
        end

        raise UnsafeEntryError, "unsafe entry path: #{name.inspect}"
      end

      # --- Entry data ---

      def compressed_bytes(entry)
        offset = local_data_offset(entry)
        data = @bytes.byteslice(offset, entry.compressed_size)
        if data.nil? || data.bytesize != entry.compressed_size
          raise MalformedPackageError,
                "truncated data for entry #{entry.name.inspect}"
        end

        data
      end

      def local_data_offset(entry)
        offset = entry.local_header_offset
        header = @bytes.byteslice(offset, LOCAL_HEADER_SIZE)
        if header.nil? || header.bytesize != LOCAL_HEADER_SIZE
          raise MalformedPackageError,
                "truncated local header for entry #{entry.name.inspect}"
        end

        sig, _ver, _flags, _method, _time, _date, _crc, _csize, _usize,
          name_len, extra_len = header.unpack("VvvvvvVVVvv")
        unless sig == LOCAL_HEADER_SIGNATURE
          raise MalformedPackageError,
                "bad local header signature for entry #{entry.name.inspect}"
        end

        local_name = @bytes.byteslice(offset + LOCAL_HEADER_SIZE, name_len)
        if local_name.nil? || local_name != entry.raw_name
          raise MalformedPackageError,
                "local header name mismatch for entry #{entry.name.inspect}"
        end

        offset + LOCAL_HEADER_SIZE + name_len + extra_len
      end

      def inflate(raw, entry)
        inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
        out = +"".b
        begin
          offset = 0
          while offset < raw.bytesize
            chunk = raw.byteslice(offset, INFLATE_CHUNK)
            offset += chunk.bytesize
            inflater.inflate(chunk) do |piece|
              append_piece(out, piece, entry)
            end
          end
          inflater.finish do |piece|
            append_piece(out, piece, entry)
          end
        rescue Zlib::Error => e
          raise MalformedPackageError,
                "invalid deflate data for entry #{entry.name.inspect}: " \
                "#{e.message}"
        ensure
          inflater.close
        end
        out
      end

      def append_piece(out, piece, entry)
        out << piece
        if out.bytesize > @max_uncompressed_size
          raise SizeLimitExceededError.new(:package_uncompressed_size,
                                           out.bytesize,
                                           @max_uncompressed_size)
        end
        return if out.bytesize <= entry.uncompressed_size

        raise MalformedPackageError,
              "inflated size exceeds declared size for entry " \
              "#{entry.name.inspect}"
      end

      def verify_content!(entry, content)
        if content.bytesize != entry.uncompressed_size
          raise MalformedPackageError,
                "size mismatch for entry #{entry.name.inspect}: " \
                "expected #{entry.uncompressed_size}, " \
                "got #{content.bytesize}"
        end
        return if Zlib.crc32(content) == entry.crc32

        raise MalformedPackageError,
              "CRC32 mismatch for entry #{entry.name.inspect}"
      end

      # --- Hazard limits ---

      def validate_limits!
        total = 0
        @entries.each do |entry|
          if entry.uncompressed_size.positive? && entry.compressed_size.zero?
            raise MalformedPackageError,
                  "zero compressed size for non-empty entry " \
                  "#{entry.name.inspect}"
          end

          validate_ratio!(entry)
          total += entry.uncompressed_size
          next unless total > @max_uncompressed_size

          raise SizeLimitExceededError.new(:package_uncompressed_size, total,
                                           @max_uncompressed_size)
        end
      end

      def validate_ratio!(entry)
        return if entry.compression_method == STORED
        return if entry.uncompressed_size < Package::MIN_RATIO_CHECK_SIZE
        return if entry.compressed_size.zero?

        ratio = entry.uncompressed_size.fdiv(entry.compressed_size)
        return if ratio <= @max_compression_ratio

        raise SizeLimitExceededError.new(:package_compression_ratio,
                                         ratio.ceil,
                                         @max_compression_ratio)
      end
    end
  end
end
