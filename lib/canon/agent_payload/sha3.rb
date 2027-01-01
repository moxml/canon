# frozen_string_literal: true

module Canon
  module AgentPayload
    # Minimal pure-Ruby SHAKE256 (FIPS 202) for the PQ delegation
    # composite key identifier (moxml/canon#524). The openssl gem locked
    # by canon's bundle (3.3.x) exposes no XOF squeeze API, so the
    # sponge is implemented here over Keccak-f[1600]; it is
    # deterministic, dependency-free and Ractor-safe.
    module Sha3
      MASK64 = 0xFFFF_FFFF_FFFF_FFFF
      RATE = 136 # SHAKE256 rate in bytes (1088 bits)

      ROTATION_OFFSETS = [
        [0, 36, 3, 41, 18],
        [1, 44, 10, 45, 2],
        [62, 6, 43, 15, 61],
        [28, 55, 25, 21, 56],
        [27, 20, 39, 8, 14],
      ].freeze

      ROUND_CONSTANTS = [
        0x0000_0000_0000_0001,
        0x0000_0000_0000_8082,
        0x8000_0000_0000_808A,
        0x8000_0000_8000_8000,
        0x0000_0000_0000_808B,
        0x0000_0000_8000_0001,
        0x8000_0000_8000_8081,
        0x8000_0000_0000_8009,
        0x0000_0000_0000_008A,
        0x0000_0000_0000_0088,
        0x0000_0000_8000_8009,
        0x0000_0000_8000_000A,
        0x0000_0000_8000_808B,
        0x8000_0000_0000_008B,
        0x8000_0000_0000_8089,
        0x8000_0000_0000_8003,
        0x8000_0000_0000_8002,
        0x8000_0000_0000_0080,
        0x0000_0000_0000_800A,
        0x8000_0000_8000_000A,
        0x8000_0000_8000_8081,
        0x8000_0000_0000_8080,
        0x0000_0000_8000_0001,
        0x8000_0000_8000_8008,
      ].freeze

      module_function

      # SHAKE256 of +data+ (String of bytes), returning +length+ bytes.
      def shake256(data, length = 32)
        bytes = data.is_a?(String) ? data.b : data.to_s.b
        state = Array.new(25, 0)

        padded = pad(bytes)
        offset = 0
        while offset < padded.bytesize
          absorb_block(state, padded, offset)
          keccak_f(state)
          offset += RATE
        end

        squeeze(state, length)
      end

      def pad(bytes)
        out = bytes.dup
        out << "\x1f".b
        pad_len = (RATE - (out.bytesize % RATE)) % RATE
        out << ("\x00".b * pad_len)
        last = out.bytesize - 1
        out.setbyte(last, out.getbyte(last) | 0x80)
        out
      end

      def absorb_block(state, bytes, offset)
        RATE.times do |i|
          state[i >> 3] ^= bytes.getbyte(offset + i) << ((i & 7) * 8)
        end
      end

      def squeeze(state, length)
        out = +"".b
        while out.bytesize < length
          RATE.times do |i|
            break if out.bytesize == length

            out << ((state[i >> 3] >> ((i & 7) * 8)) & 0xFF)
          end
          keccak_f(state) if out.bytesize < length
        end
        out
      end

      def keccak_f(state)
        ROUND_CONSTANTS.each do |round_constant|
          # theta
          c = (0...5).map do |x|
            state[x] ^ state[x + 5] ^ state[x + 10] ^ state[x + 15] ^
              state[x + 20]
          end
          d = (0...5).map do |x|
            c[(x - 1) % 5] ^ rotate_left(c[(x + 1) % 5], 1)
          end
          5.times do |y|
            5.times { |x| state[x + (5 * y)] ^= d[x] }
          end

          # rho and pi
          b = Array.new(25, 0)
          5.times do |y|
            5.times do |x|
              nx = y
              ny = ((2 * x) + (3 * y)) % 5
              b[nx + (5 * ny)] = rotate_left(
                state[x + (5 * y)], ROTATION_OFFSETS[x][y]
              )
            end
          end

          # chi
          5.times do |y|
            5.times do |x|
              bx = b[x + (5 * y)]
              bx1 = b[((x + 1) % 5) + (5 * y)]
              bx2 = b[((x + 2) % 5) + (5 * y)]
              state[x + (5 * y)] =
                bx ^ (((~bx1) & MASK64) & bx2)
            end
          end

          # iota
          state[0] ^= round_constant
        end
        state
      end

      def rotate_left(value, shift)
        return value if shift.zero?

        ((value << shift) | (value >> (64 - shift))) & MASK64
      end

      private_class_method :pad, :absorb_block, :squeeze, :keccak_f,
                           :rotate_left
    end
  end
end
