# frozen_string_literal: true

require "zlib"

# Minimal pure-Ruby PDF writer for the Factur-X extraction specs
# (moxml/canon#532). Produces ordinary PDF objects, xref table and
# trailer so the specs exercise the parser against real container
# structure; malformed inputs are produced by mutating the output.
module FacturxPdfBuilder
  module_function

  def build(objects, root: 1, trailer_extra: "", header: true,
            eof: true)
    out = +"".b
    out << "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n".b if header
    offsets = {}
    objects.each do |num, body|
      offsets[num] = out.bytesize
      out << "#{num} 0 obj\n".b << body.b << "\nendobj\n".b
    end
    xref_pos = out.bytesize
    size = objects.keys.max.to_i + 1
    out << xref_table(offsets, size).b
    out << "trailer\n<< /Size #{size} /Root #{root} 0 R".b
    out << trailer_extra.b << " >>\nstartxref\n".b
    out << xref_pos.to_s.b << "\n".b
    out << "%%EOF\n".b if eof
    out
  end

  def xref_table(offsets, size)
    lines = "xref\n0 #{size}\n0000000000 65535 f \n"
    (1...size).each do |num|
      lines << if offsets[num]
                 format("%010d 00000 n \n", offsets[num])
               else
                 "0000000000 00000 f \n"
               end
    end
    lines
  end

  def stream_object(data, dict_prefix: "", compress: true, extra_dict: "")
    body = compress ? Zlib::Deflate.deflate(data) : data
    filter = compress ? "/Filter /FlateDecode " : ""
    dict = "<< /Type /EmbeddedFile #{dict_prefix}#{filter}" \
           "#{extra_dict}/Length #{body.bytesize} >>\n" \
           "stream\n".b
    dict + body.b + "\nendstream".b
  end

  def simple_pdf(xml:, filename: "factur-x.xml",
                 compress: true, subtype: "text/xml",
                 relationship: "Alternative", description: nil,
                 extra_dict: "")
    subtype_part = if subtype
                     "/Subtype /#{subtype.gsub('/', '#2F')} "
                   else
                     ""
                   end
    desc = description ? "/Desc (#{description}) " : ""
    filespec = "<< /Type /Filespec /F (#{filename}) /UF (#{filename}) " \
               "/EF << /F 5 0 R >> #{relationship_part(relationship)}" \
               "#{desc}>>"
    stream = stream_object(
      xml,
      dict_prefix: subtype_part,
      extra_dict: extra_dict,
      compress: compress,
    )
    build({
            1 => "<< /Type /Catalog /Pages 2 0 R " \
                 "/Names << /EmbeddedFiles << /Names [(#{filename}) 4 0 R] >> >> " \
                 "/AF [4 0 R] >>",
            2 => "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            3 => "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] >>",
            4 => filespec,
            5 => stream,
          })
  end

  def relationship_part(relationship)
    relationship ? "/AFRelationship /#{relationship} " : ""
  end
end
