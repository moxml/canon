# frozen_string_literal: true

require "zlib"

# Synthetic PDF fixtures for the PDF text extraction and word-level
# diff specs (moxml/canon#537). Documents are assembled in memory from
# plain Ruby strings with a minimal writer — no binary fixtures and no
# external tools.
module PdfFixtures
  DEFAULT_FONTS = {
    "F1" => { type: :simple, encoding: "WinAnsiEncoding" },
  }.freeze

  module_function

  def serialize(objects:, root: 1, trailer_extra: "", version: "1.4")
    out = +"%PDF-#{version}\n%\xE2\xE3\xCF\xD3\n".b
    offsets = {}
    objects.keys.sort.each do |id|
      offsets[id] = out.bytesize
      out << "#{id} 0 obj\n".b
      out << objects[id].to_s.b
      out << "\nendobj\n".b
    end
    xref_offset = out.bytesize
    count = objects.keys.max || 0
    out << "xref\n0 #{count + 1}\n".b
    out << "0000000000 65535 f \n".b
    (1..count).each do |id|
      entry = if offsets.key?(id)
                format("%010d 00000 n \n", offsets[id])
              else
                "0000000000 00000 f \n"
              end
      out << entry.b
    end
    out << "trailer\n<< /Size #{count + 1} /Root #{root} 0 R".b
    out << trailer_extra.to_s.b
    out << " >>\nstartxref\n#{xref_offset}\n%%EOF\n".b
    out
  end

  def build(pages:, fonts: nil, compress: false, trailer_extra: "",
            catalog_extra: "", pages_extra: "")
    font_specs = fonts || DEFAULT_FONTS
    next_id = 2
    page_entries = normalize_pages(pages).map do |contents|
      page_id = (next_id += 1)
      content_ids = contents.map { next_id += 1 }
      [page_id, content_ids, contents]
    end
    font_entries = {}
    font_specs.each do |name, spec|
      font_id = (next_id += 1)
      tu_id = spec[:to_unicode] ? (next_id += 1) : nil
      font_entries[name] = { id: font_id, spec: spec, tu_id: tu_id }
    end

    objects = {}
    objects[1] = "<< /Type /Catalog /Pages 2 0 R#{catalog_extra} >>"
    font_resources = font_entries.map do |name, entry|
      "/#{name} #{entry[:id]} 0 R"
    end.join(" ")
    kids = page_entries.map { |entry| "#{entry[0]} 0 R" }.join(" ")
    objects[2] = "<< /Type /Pages /Kids [#{kids}] /Count " \
                 "#{page_entries.length} /Resources << /Font << " \
                 "#{font_resources} >> >>#{pages_extra} >>"

    page_entries.each do |page_id, content_ids, contents|
      objects[page_id] = page_object(content_ids)
      content_ids.each_with_index do |content_id, index|
        objects[content_id] = stream_object(
          contents[index], compress: compress
        )
      end
    end
    font_entries.each_value do |entry|
      objects[entry[:id]] = font_object(entry[:spec], entry[:tu_id])
      if entry[:tu_id]
        objects[entry[:tu_id]] = stream_object(entry[:spec][:to_unicode])
      end
    end
    serialize(objects: objects, trailer_extra: trailer_extra)
  end

  def normalize_pages(pages)
    Array(pages).map do |page|
      case page
      when Hash then normalize_contents(page[:contents] || page["contents"])
      when Array then page.map(&:to_s)
      else [page.to_s]
      end
    end
  end

  def normalize_contents(contents)
    contents.is_a?(Array) ? contents.map(&:to_s) : [contents.to_s]
  end

  def page_object(content_ids)
    ref = if content_ids.length == 1
            "#{content_ids.first} 0 R"
          else
            "[#{content_ids.map { |id| "#{id} 0 R" }.join(' ')}]"
          end
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] " \
      "/Contents #{ref} >>"
  end

  def stream_object(data, compress: false)
    bytes = data.to_s.b
    bytes = Zlib::Deflate.deflate(bytes) if compress
    filter = compress ? " /Filter /FlateDecode" : ""
    "<< /Length #{bytes.bytesize}#{filter} >>\nstream\n".b + bytes +
      "\nendstream".b
  end

  def font_object(spec, tu_id)
    case spec[:type]
    when :type0
      to_unicode = tu_id ? " /ToUnicode #{tu_id} 0 R" : ""
      "<< /Type /Font /Subtype /Type0 /BaseFont /TestCID " \
        "/Encoding /Identity-H /DescendantFonts []#{to_unicode} >>"
    else
      encoding = if spec[:differences]
                   differences_encoding(spec)
                 else
                   "/#{spec[:encoding] || 'WinAnsiEncoding'}"
                 end
      to_unicode = tu_id ? " /ToUnicode #{tu_id} 0 R" : ""
      "<< /Type /Font /Subtype /Type1 /BaseFont /TestFont " \
        "/Encoding #{encoding}#{to_unicode} >>"
    end
  end

  def differences_encoding(spec)
    base = spec[:base] || "WinAnsiEncoding"
    names = spec[:differences].map do |entry|
      entry.is_a?(Integer) ? entry.to_s : "/#{entry}"
    end
    "<< /BaseEncoding /#{base} /Differences [#{names.join(' ')}] >>"
  end

  def to_unicode_cmap(mapping, code_width: 1)
    lines = mapping.map do |code, text|
      src = format("%0#{code_width * 2}X", code)
      dst = text.encode(Encoding::UTF_16BE).unpack1("H*").upcase
      "<#{src}> <#{dst}>"
    end
    <<~CMAP
      /CIDInit /ProcSet findresource begin
      12 dict begin
      begincmap
      1 begincodespacerange
      <#{'00' * code_width}> <#{'FF' * code_width}>
      endcodespacerange
      #{lines.length} beginbfchar
      #{lines.join("\n")}
      endbfchar
      endcmap
      CMapName currentdict /CMap defineresource pop
      end
      end
    CMAP
  end

  def to_unicode_range_cmap(low, high, dst_start, code_width: 1)
    digits = code_width * 2
    src_low = format("%0#{digits}X", low)
    src_high = format("%0#{digits}X", high)
    dst = format("%04X", dst_start)
    <<~CMAP
      /CIDInit /ProcSet findresource begin
      12 dict begin
      begincmap
      1 beginbfrange
      <#{src_low}> <#{src_high}> <#{dst}>
      endbfrange
      endcmap
      CMapName currentdict /CMap defineresource pop
      end
      end
    CMAP
  end

  def text_content(lines, font: "F1", size: 12, x_pos: 72, y_pos: 720,
                   leading: 18)
    ops = +""
    lines.each_with_index do |line, index|
      ops << "0 -#{leading} Td\n" if index.positive?
      ops << "(#{escape_literal(line)}) Tj\n"
    end
    "BT\n/#{font} #{size} Tf\n#{x_pos} #{y_pos} Td\n#{ops}ET\n"
  end

  def escape_literal(text)
    text.to_s.gsub(/[\\()]/) { |char| "\\#{char}" }
  end

  def simple_pdf(lines, **options)
    build(pages: [text_content(lines)], **options)
  end
end
