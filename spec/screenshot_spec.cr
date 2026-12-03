require "spec"
require "compress/zlib"
require "file_utils"
require "../src/garnet-engine"

private def picture(width : Int32, height : Int32, & : Int32, Int32 -> {UInt8, UInt8, UInt8}) : Garnet::Graphics::Image
  bytes = Bytes.new(width * height * 4)
  height.times do |y|
    width.times do |x|
      r, g, b = yield x, y
      offset = (y * width + x) * 4
      bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3] = r, g, b, 255_u8
    end
  end
  Garnet::Graphics::Image.new(width, height, bytes)
end

# A straightforward decoder written from the QOI specification, to check
# the encoder against.
private def decode_qoi(bytes : Bytes) : {Int32, Int32, Bytes}
  String.new(bytes[0, 4]).should eq("qoif")
  width = IO::ByteFormat::BigEndian.decode(UInt32, bytes[4, 4]).to_i
  height = IO::ByteFormat::BigEndian.decode(UInt32, bytes[8, 4]).to_i
  bytes[12].should eq(3)
  bytes[bytes.size - 8, 8].should eq(Bytes[0, 0, 0, 0, 0, 0, 0, 1])
  pixels = Bytes.new(width * height * 3)
  index = Array({UInt8, UInt8, UInt8}).new(64, {0_u8, 0_u8, 0_u8})
  indexed = Array(Bool).new(64, false)
  r, g, b = 0_u8, 0_u8, 0_u8
  position = 14
  written = 0
  run = 0
  while written < width * height
    if run > 0
      run -= 1
    else
      tag = bytes[position]
      position += 1
      if tag == 0xFE
        r, g, b = bytes[position], bytes[position + 1], bytes[position + 2]
        position += 3
      elsif tag >> 6 == 0
        r, g, b = index[tag]
      elsif tag >> 6 == 1
        r = r &+ ((tag >> 4) & 3) &- 2
        g = g &+ ((tag >> 2) & 3) &- 2
        b = b &+ (tag & 3) &- 2
      elsif tag >> 6 == 2
        dg = (tag & 0x3F).to_i - 32
        second = bytes[position]
        position += 1
        g = (g.to_i + dg).to_u8!
        r = (r.to_i + dg + (second >> 4).to_i - 8).to_u8!
        b = (b.to_i + dg + (second & 0xF).to_i - 8).to_u8!
      else
        run = (tag & 0x3F).to_i
      end
    end
    index[(r.to_i * 3 + g.to_i * 5 + b.to_i * 7 + 255 * 11) % 64] = {r, g, b}
    pixels[written * 3], pixels[written * 3 + 1], pixels[written * 3 + 2] = r, g, b
    written += 1
  end
  position.should eq(bytes.size - 8)
  {width, height, pixels}
end

private def png_pixels(bytes : Bytes) : Bytes
  idat = bytes.size.times.find { |i| String.new(bytes[i, 4]) == "IDAT" rescue false }.not_nil!
  length = IO::ByteFormat::BigEndian.decode(UInt32, bytes[idat - 4, 4])
  Compress::Zlib::Reader.open(IO::Memory.new(bytes[idat + 4, length])) { |zlib| zlib.getb_to_end }
end

describe Garnet::App::Screenshot do
  it "picks the format from the file extension" do
    Garnet::App::Screenshot::Format.for("shots/frame-00001.png").should eq(Garnet::App::Screenshot::Format::PNG)
    Garnet::App::Screenshot::Format.for("frame.QOI").should eq(Garnet::App::Screenshot::Format::QOI)
    Garnet::App::Screenshot::Format.for(Path["frame.ppm"]).should eq(Garnet::App::Screenshot::Format::PPM)
    Garnet::App::Screenshot::Format.for("frame").should eq(Garnet::App::Screenshot::Format::PNG)
  end

  it "round-trips every QOI operation" do
    # Runs (including one longer than 62), index hits, small and luma
    # differences, wrapped differences and full RGB values.
    image = picture(97, 9) do |x, y|
      case y
      when 0 then {0_u8, 0_u8, 0_u8}
      when 1 then {(x // 3 * 2).to_u8, (x // 3 * 2 + 1).to_u8, (x // 3 * 2).to_u8}
      when 2 then {(x % 2 * 200).to_u8, 7_u8, (x % 2 * 50).to_u8}
      when 3 then {(250 + x).to_u8!, (x * 17).to_u8!, (x * 7).to_u8!}
      when 4 then {(x * 10).to_u8!, (x * 12).to_u8!, (x * 11).to_u8!}
      else        {((x * 31 + y * 7) % 256).to_u8, ((x * x + y) % 256).to_u8, ((x ^ y) * 3 % 256).to_u8}
      end
    end
    io = IO::Memory.new
    Garnet::App::Screenshot.write_qoi(image, io)
    width, height, pixels = decode_qoi(io.to_slice)
    {width, height}.should eq({97, 9})
    pixels.should eq(Garnet::App::Screenshot.rgb(image))
  end

  it "writes each format to disk" do
    image = picture(5, 4) { |x, y| {(x * 50).to_u8, (y * 60).to_u8, 128_u8} }
    directory = File.tempname("garnet-screenshot")
    begin
      Garnet::App::Screenshot.write(image, File.join(directory, "a.png"))
      Garnet::App::Screenshot.write(image, File.join(directory, "a.qoi"))
      Garnet::App::Screenshot.write(image, File.join(directory, "a.ppm"))
      File.read(File.join(directory, "a.png")).to_slice[1, 3].should eq("PNG".to_slice)
      decode_qoi(File.read(File.join(directory, "a.qoi")).to_slice)[2].should eq(Garnet::App::Screenshot.rgb(image))
      File.read(File.join(directory, "a.ppm")).should start_with("P6\n5 4\n255\n")
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "compresses PNGs at the fast level by default and accepts any zlib level" do
    Garnet::App::Screenshot::FAST_PNG_LEVEL.should eq(Compress::Deflate::BEST_SPEED)
    image = picture(64, 64) { |x, y| {(x * 4).to_u8, (y * 4).to_u8, ((x + y) * 2).to_u8} }
    expected = Bytes.new(64 * (1 + 64 * 3))
    rgb = Garnet::App::Screenshot.rgb(image)
    64.times { |y| rgb[y * 192, 192].copy_to(expected[y * 193 + 1, 192]) }
    sizes = [0, 1, 9].map do |level|
      io = IO::Memory.new
      Garnet::App::Screenshot.write_png(image, io, level: level)
      png_pixels(io.to_slice).should eq(expected)
      io.size
    end
    sizes[0].should be > sizes[1]
    default = IO::Memory.new
    fast = IO::Memory.new
    Garnet::App::Screenshot.write_png(image, default)
    Garnet::App::Screenshot.write_png(image, fast, level: Compress::Deflate::BEST_SPEED)
    default.to_slice.should eq(fast.to_slice)
    expect_raises(ArgumentError, /0..9/) { Garnet::App::Screenshot.write_png(image, IO::Memory.new, level: 10) }
  end
end
