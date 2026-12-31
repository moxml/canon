# frozen_string_literal: true

require "zlib"

# Minimal pure-Ruby ZIP writer for the package specs (moxml/canon#457).
# It writes real ZIP containers (local headers, central directory,
# end-of-central-directory, optional ZIP64 records) so the specs
# exercise the reader against genuine archives — deflated and stored
# entries, timestamps, entry order and ZIP64 layouts are all
# controllable from the spec.
#
# Entry spec keys (Hash):
#   :name              part path (String; may be binary)
#   :data              uncompressed payload (default "")
#   :compress          true (deflate, default) or false (stored)
#   :method            override the compression method id
#   :flags             override the general-purpose flags (default 0x0800)
#   :crc               override the CRC32 (default of :data)
#   :uncompressed_size override the declared uncompressed size
#   :compressed_size   override the declared compressed size
#   :compressed_data   override the stored payload bytes
#   :zip64             force a ZIP64 extended-information extra field
module ZipBuilder
  LOCAL_SIGNATURE = 0x04034b50
  CENTRAL_SIGNATURE = 0x02014b50
  EOCD_SIGNATURE = 0x06054b50
  ZIP64_EOCD_SIGNATURE = 0x06064b50
  ZIP64_LOCATOR_SIGNATURE = 0x07064b50
  SENTINEL_16 = 0xFFFF
  SENTINEL_32 = 0xFFFFFFFF
  UTF8_FLAG = 0x0800

  module_function

  # @param entries [Array<Hash>] entry specs (see module docs)
  # @param zip64 [Boolean] emit ZIP64 end records and size sentinels
  # @param dos_time [Integer] DOS modification time field
  # @param dos_date [Integer] DOS modification date field
  # @param comment [String] EOCD comment
  # @return [String] the ZIP archive bytes
  def build(entries, zip64: false, dos_time: 0, dos_date: 0x0021,
            comment: "")
    out = +"".b
    central = +"".b
    entries.each do |spec|
      append_entry(out, central, spec, zip64, dos_time, dos_date)
    end
    cd_offset = out.bytesize
    out << central
    append_end_records(out, entries.size, central.bytesize, cd_offset,
                       zip64, comment)
    out
  end

  def append_entry(out, central, spec, zip64, dos_time, dos_date)
    name = spec.fetch(:name).b
    data = spec.fetch(:data, "").b
    compress = spec.fetch(:compress, true)
    method = spec.fetch(:method, compress ? 8 : 0)
    payload = entry_payload(spec, data, method)
    crc = spec.fetch(:crc, Zlib.crc32(data))
    usize = spec.fetch(:uncompressed_size, data.bytesize)
    csize = spec.fetch(:compressed_size, payload.bytesize)
    flags = spec.fetch(:flags, UTF8_FLAG)
    local_offset = out.bytesize
    z64 = zip64 || spec[:zip64] || usize >= SENTINEL_32 ||
      csize >= SENTINEL_32 || local_offset >= SENTINEL_32
    local_extra = z64 ? zip64_extra(usize, csize, nil) : "".b
    central_extra = z64 ? zip64_extra(usize, csize, local_offset) : "".b
    out << [LOCAL_SIGNATURE, 45, flags, method, dos_time, dos_date, crc,
            z64 ? SENTINEL_32 : csize, z64 ? SENTINEL_32 : usize,
            name.bytesize, local_extra.bytesize].pack("VvvvvvVVVvv")
    out << name << local_extra << payload
    central << [CENTRAL_SIGNATURE, 45, 45, flags, method, dos_time,
                dos_date, crc, z64 ? SENTINEL_32 : csize,
                z64 ? SENTINEL_32 : usize, name.bytesize,
                central_extra.bytesize, 0, 0, 0, 0,
                z64 ? SENTINEL_32 : local_offset]
      .pack("VvvvvvvVVVvvvvvVV")
    central << name << central_extra
  end

  def entry_payload(spec, data, method)
    return spec[:compressed_data].b if spec.key?(:compressed_data)
    return deflate(data) if method == 8

    data
  end

  def deflate(data)
    deflater = Zlib::Deflate.new(Zlib::BEST_COMPRESSION, -Zlib::MAX_WBITS)
    deflater.deflate(data, Zlib::FINISH)
  ensure
    deflater&.close
  end

  def zip64_extra(usize, csize, offset)
    values = [usize, csize]
    values << offset unless offset.nil?
    data = values.pack("Q*")
    [0x0001, data.bytesize].pack("vv") + data
  end

  def append_end_records(out, count, cd_size, cd_offset, zip64, comment)
    comment_bytes = comment.to_s.b
    if zip64
      record_offset = out.bytesize
      out << [ZIP64_EOCD_SIGNATURE, 44, 45, 45, 0, 0, count, count,
              cd_size, cd_offset].pack("VQvvVVQQQQ")
      out << [ZIP64_LOCATOR_SIGNATURE, 0, record_offset, 1].pack("VVQV")
      out << [EOCD_SIGNATURE, 0, 0, SENTINEL_16, SENTINEL_16,
              SENTINEL_32, SENTINEL_32, comment_bytes.bytesize]
        .pack("VvvvvVVv")
    else
      out << [EOCD_SIGNATURE, 0, 0, count, count, cd_size, cd_offset,
              comment_bytes.bytesize].pack("VvvvvVVv")
    end
    out << comment_bytes
  end
end
