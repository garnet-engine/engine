require "compress/zlib"
require "digest/crc32"

module Garnet::App
  # Writes rendered images for captures and smoke tests.
  #
  # The file extension picks the format:
  #
  # - `.png`: 8-bit RGB PNG, compressed at `png_level`. The default,
  #   `FAST_PNG_LEVEL`, is about twice as fast as zlib's default level for
  #   files about 5% larger.
  # - `.qoi`: [QOI](https://qoiformat.org), lossless, about 5x faster than
  #   fast PNG and usually smaller. Use it for bulk captures; most image
  #   viewers need a plugin, and `ffmpeg` reads it.
  # - `.ppm`: binary PPM, uncompressed: the fastest to write, and the largest.
  #
  # Writing a 1920×1200 Lantern Quay frame (Apple M5 Max, `--release`):
  #
  # | format | time | size |
  # | --- | ---: | ---: |
  # | PNG, zlib level 6 (the old default) | 161 ms | 4.0 MB |
  # | PNG, level 1 (`FAST_PNG_LEVEL`) | 81 ms | 4.2 MB |
  # | QOI | 16 ms | 3.6 MB |
  # | PPM | 1.4 ms | 6.9 MB |
  module Screenshot
    # zlib level `.png` files use unless `png_level` is changed.
    FAST_PNG_LEVEL = Compress::Deflate::BEST_SPEED

    # zlib compression level for `.png` files, from 0 (store) to 9 (smallest).
    class_property png_level : Int32 = FAST_PNG_LEVEL

    # An output format, chosen by file extension.
    enum Format
      PNG
      QOI
      PPM

      # Returns the format for *path*'s extension: `.qoi`, `.ppm` or else PNG.
      def self.for(path : Path | String) : Format
        case File.extname(path.to_s).downcase
        when ".qoi" then QOI
        when ".ppm" then PPM
        else             PNG
        end
      end
    end

    private SRGB = Array(UInt8).new(256) do |byte|
      value = byte / 255.0
      encoded = value <= 0.0031308 ? value * 12.92 : 1.055 * value ** (1.0 / 2.4) - 0.055
      (encoded * 255).round.clamp(0, 255).to_u8
    end

    # Returns tightly packed top-down RGB bytes, sRGB-encoded. Linear images
    # are converted; sRGB images are copied.
    def self.rgb(image : Graphics::Image) : Bytes
      rgb(image, Bytes.new(image.width * image.height * 3))
    end

    # Writes tightly packed top-down sRGB-encoded RGB bytes for *image* into
    # *into* (which must be at least `image.width * image.height * 3` bytes)
    # and returns the populated slice. Reuses *into* with zero allocations.
    def self.rgb(image : Graphics::Image, into : Bytes) : Bytes
      needed = image.width * image.height * 3
      raise ArgumentError.new("RGB target buffer too small (#{into.size} < #{needed})") if into.size < needed
      rgba = image.bytes
      table = image.color_space.linear? ? SRGB.to_unsafe : Pointer(UInt8).null
      raise ArgumentError.new("Image bytes are shorter than its rows") if rgba.size < image.row_stride * (image.height - 1) + image.width * 4
      output = into.to_unsafe
      image.height.times do |y|
        input = rgba.to_unsafe + y * image.row_stride
        if table
          image.width.times do
            output[0] = table[input[0]]
            output[1] = table[input[1]]
            output[2] = table[input[2]]
            input += 4
            output += 3
          end
        else
          image.width.times do
            output[0] = input[0]
            output[1] = input[1]
            output[2] = input[2]
            input += 4
            output += 3
          end
        end
      end
      into[0, needed]
    end

    # Writes *image* to *path* in the `Format` its extension names.
    def self.write(image : Graphics::Image, path : Path | String, *, level : Int32 = png_level) : Nil
      Dir.mkdir_p(File.dirname(path.to_s))
      File.open(path, "wb") do |io|
        case Format.for(path)
        in .png? then write_png(image, io, level: level)
        in .qoi? then write_qoi(image, io)
        in .ppm? then write_ppm(image, io)
        end
      end
    end

    # Writes *image* as an 8-bit RGB PNG compressed at zlib *level*.
    def self.write_png(image : Graphics::Image, io : IO, *, level : Int32 = png_level) : Nil
      unless Compress::Deflate::NO_COMPRESSION <= level <= Compress::Deflate::BEST_COMPRESSION
        raise ArgumentError.new("PNG compression level must be within 0..9, got #{level}")
      end
      rgb = rgb(image)
      io.write(Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
      header = IO::Memory.new
      header.write_bytes(image.width.to_u32, IO::ByteFormat::BigEndian)
      header.write_bytes(image.height.to_u32, IO::ByteFormat::BigEndian)
      header.write(Bytes[8, 2, 0, 0, 0])
      chunk(io, "IHDR", header.to_slice)
      data = IO::Memory.new(rgb.size // 2)
      Compress::Zlib::Writer.open(data, level: level) do |zlib|
        stride = image.width * 3
        image.height.times do |y|
          zlib.write_byte(0_u8)
          zlib.write(rgb[y * stride, stride])
        end
      end
      chunk(io, "IDAT", data.to_slice)
      chunk(io, "IEND", Bytes.empty)
    end

    # Writes *image* as binary PPM.
    def self.write_ppm(image : Graphics::Image, io : IO) : Nil
      io << "P6\n" << image.width << ' ' << image.height << "\n255\n"
      io.write(rgb(image))
    end

    # Writes *image* as a 3-channel sRGB QOI image.
    def self.write_qoi(image : Graphics::Image, io : IO) : Nil
      rgb = rgb(image)
      pixels = image.width.to_i64 * image.height
      # Worst case: a 4-byte QOI_OP_RGB per pixel, plus header and end marker.
      encoded = Bytes.new(14 + pixels * 4 + 8)
      cursor = encoded.to_unsafe
      "qoif".each_byte { |byte| cursor.value = byte; cursor += 1 }
      cursor = big_endian(cursor, image.width.to_u32)
      cursor = big_endian(cursor, image.height.to_u32)
      cursor[0] = 3_u8 # RGB
      cursor[1] = 0_u8 # sRGB with linear alpha
      cursor += 2
      seen = StaticArray(UInt32, 64).new(0_u32)
      previous = 0x000000FF_u32 # r, g, b, a packed big-endian; a is always 255
      run = 0
      source = rgb.to_unsafe
      pixels.times do |index|
        r, g, b = source[0], source[1], source[2]
        source += 3
        pixel = (r.to_u32 << 24) | (g.to_u32 << 16) | (b.to_u32 << 8) | 0xFF_u32
        if pixel == previous
          run += 1
          if run == 62 || index == pixels - 1
            cursor.value = (0xC0 | (run - 1)).to_u8
            cursor += 1
            run = 0
          end
          next
        end
        if run > 0
          cursor.value = (0xC0 | (run - 1)).to_u8
          cursor += 1
          run = 0
        end
        slot = (r.to_i32 * 3 + g.to_i32 * 5 + b.to_i32 * 7 + 255 * 11) % 64
        if seen[slot] == pixel
          cursor.value = slot.to_u8
          cursor += 1
        else
          seen[slot] = pixel
          pr, pg, pb = (previous >> 24).to_u8!, (previous >> 16).to_u8!, (previous >> 8).to_u8!
          dr = r.to_i32 - pr.to_i32
          dg = g.to_i32 - pg.to_i32
          db = b.to_i32 - pb.to_i32
          # Differences wrap modulo 256, as in the reference encoder.
          dr = (dr + 128) % 256 - 128
          dg = (dg + 128) % 256 - 128
          db = (db + 128) % 256 - 128
          dr_dg = dr - dg
          db_dg = db - dg
          if -2 <= dr <= 1 && -2 <= dg <= 1 && -2 <= db <= 1
            cursor.value = (0x40 | ((dr + 2) << 4) | ((dg + 2) << 2) | (db + 2)).to_u8
            cursor += 1
          elsif -32 <= dg <= 31 && -8 <= dr_dg <= 7 && -8 <= db_dg <= 7
            cursor[0] = (0x80 | (dg + 32)).to_u8
            cursor[1] = (((dr_dg + 8) << 4) | (db_dg + 8)).to_u8
            cursor += 2
          else
            cursor[0] = 0xFE_u8
            cursor[1] = r
            cursor[2] = g
            cursor[3] = b
            cursor += 4
          end
        end
        previous = pixel
      end
      7.times { cursor.value = 0_u8; cursor += 1 }
      cursor.value = 1_u8
      cursor += 1
      io.write(encoded[0, cursor.address - encoded.to_unsafe.address])
    end

    private def self.big_endian(cursor : Pointer(UInt8), value : UInt32) : Pointer(UInt8)
      cursor[0] = (value >> 24).to_u8!
      cursor[1] = (value >> 16).to_u8!
      cursor[2] = (value >> 8).to_u8!
      cursor[3] = value.to_u8!
      cursor + 4
    end

    private def self.chunk(io : IO, kind : String, data : Bytes) : Nil
      io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
      io << kind
      io.write(data)
      crc = Digest::CRC32.update(kind.to_slice, Digest::CRC32.initial)
      # zlib's crc32 returns 0 for an empty (NULL) buffer instead of the
      # running checksum, which corrupted every IEND chunk.
      crc = Digest::CRC32.update(data, crc) unless data.empty?
      io.write_bytes(crc, IO::ByteFormat::BigEndian)
    end
  end
end
