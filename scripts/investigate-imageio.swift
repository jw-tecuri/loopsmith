// Run: swift scripts/investigate-imageio.swift [output-directory] [--profile]
// Uses the same ImageIO GIF options and opaque sRGB input representation as Automatic.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

struct Raster {
    let width: Int, height: Int, rgba: [UInt8]
    init(_ width: Int, _ height: Int, pixel: (Int,Int) -> [UInt8]) {
        self.width = width; self.height = height
        var bytes = [UInt8](); bytes.reserveCapacity(width*height*4)
        for y in 0..<height { for x in 0..<width { bytes += pixel(x,y) + [255] } }
        rgba = bytes
    }
    var image: CGImage {
        CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,
            bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            provider:CGDataProvider(data:Data(rgba) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
    }
}
func hash(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
func pixels(_ image: CGImage) -> [UInt8] {
    var rgba = [UInt8](repeating:0,count:image.width*image.height*4)
    rgba.withUnsafeMutableBytes {
        let context = CGContext(data:$0.baseAddress,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
    }
    return rgba
}
func color(_ bytes: [UInt8], _ offset: Int) -> Int { Int(bytes[offset])<<16 | Int(bytes[offset+1])<<8 | Int(bytes[offset+2]) }
func encode(_ frames: [Raster], to url: URL) throws -> Double {
    let began = Date()
    let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.gif.identifier as CFString,frames.count,nil)!
    CGImageDestinationSetProperties(destination,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
    for frame in frames {
        CGImageDestinationAddImage(destination,frame.image,[kCGImagePropertyGIFDictionary:[
            kCGImagePropertyGIFDelayTime:0.1,kCGImagePropertyGIFUnclampedDelayTime:0.1]] as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else { throw NSError(domain:"ImageIO investigation",code:1) }
    return Date().timeIntervalSince(began)
}
func png(_ image: CGImage, _ url: URL) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(destination,image,nil)
    precondition(CGImageDestinationFinalize(destination))
}
func structure(_ data: Data) -> [String:Any] {
    let bytes = [UInt8](data)
    func word(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i+1])<<8 }
    func palette(_ start: Int, _ entries: Int) -> [String:Any] {
        let table = Data(bytes[start..<start+entries*3])
        let colors = stride(from:start,to:start+entries*3,by:3).map { color(bytes,$0) }
        return ["entries":entries,"distinctEntries":Set(colors).count,"sha256":hash(table),
                "rgbHex":colors.map { String(format:"%06x",$0) }]
    }
    var offset = 13, global: [String:Any] = [:], frames = [[String:Any]](), extensions = [String]()
    var gce: [String:Any] = [:]
    if bytes[10] & 128 != 0 {
        let entries = 1 << (Int(bytes[10]&7)+1); global = palette(offset,entries); offset += entries*3
    }
    func skipBlocks() {
        while bytes[offset] != 0 { offset += Int(bytes[offset])+1 }
        offset += 1
    }
    while offset < bytes.count {
        let marker = bytes[offset]; offset += 1
        if marker == 0x3B { break }
        if marker == 0x21 {
            let kind = bytes[offset]; offset += 1
            if kind == 0xF9 {
                gce = ["disposal":Int((bytes[offset+1]>>2)&7),"transparent":bytes[offset+1]&1 != 0,
                       "delayCS":word(offset+2)]
            } else if kind == 0xFF {
                extensions.append(String(decoding:bytes[(offset+1)..<(offset+1+Int(bytes[offset]))],as:UTF8.self))
            }
            skipBlocks(); continue
        }
        precondition(marker == 0x2C)
        var frame = gce; gce = [:]
        frame["left"] = word(offset); frame["top"] = word(offset+2)
        frame["width"] = word(offset+4); frame["height"] = word(offset+6)
        let flags = bytes[offset+8]; offset += 9
        frame["interlaced"] = flags&64 != 0
        if flags&128 != 0 {
            let entries = 1 << (Int(flags&7)+1); frame["localPalette"] = palette(offset,entries); offset += entries*3
        }
        frame["lzwMinimumCodeSize"] = Int(bytes[offset]); offset += 1
        skipBlocks(); frames.append(frame)
    }
    return ["signature":String(decoding:bytes.prefix(6),as:UTF8.self),"width":word(6),"height":word(8),
            "globalPalette":global,"frames":frames,"applicationExtensions":extensions]
}
func analyze(_ name: String, frames: [Raster], folder: URL) throws -> [String:Any] {
    let url = folder.appendingPathComponent(name+".gif")
    let elapsed = try encode(frames,to:url)
    let data = try Data(contentsOf:url)
    let source = CGImageSourceCreateWithURL(url as CFURL,nil)!
    var result = structure(data), decodedHashes = [String](), counts = [Int](), mse = [Double]()
    var firstPixels = [UInt8]()
    for i in 0..<CGImageSourceGetCount(source) {
        let image = CGImageSourceCreateImageAtIndex(source,i,nil)!, rgba = pixels(image)
        if i == 0 { firstPixels = rgba; png(image,folder.appendingPathComponent(name+"-decoded.png")) }
        decodedHashes.append(hash(Data(rgba)))
        counts.append(Set(stride(from:0,to:rgba.count,by:4).map { color(rgba,$0) }).count)
        if i < frames.count && rgba.count == frames[i].rgba.count {
            var squared = 0.0
            for p in stride(from:0,to:rgba.count,by:4) { for c in 0..<3 {
                let d = Double(rgba[p+c])-Double(frames[i].rgba[p+c]); squared += d*d
            } }
            mse.append(squared/Double(rgba.count/4*3))
        }
    }
    png(frames[0].image,folder.appendingPathComponent(name+"-source.png"))
    let original = frames[0]
    var mapping = [Int:Set<Int>]()
    for p in stride(from:0,to:firstPixels.count,by:4) { mapping[color(original.rgba,p),default:[]].insert(color(firstPixels,p)) }
    let multi = mapping.values.filter { $0.count > 1 }.count
    var periods = [String:Double]()
    for period in [1,2,3,4,8,16] where period < original.height {
        var equal = 0, count = 0
        for y in period..<original.height { for x in 0..<original.width {
            if color(firstPixels,(y*original.width+x)*4) == color(firstPixels,((y-period)*original.width+x)*4) { equal += 1 }
            count += 1
        } }
        periods[String(period)] = Double(equal)/Double(count)
    }
    result["name"] = name; result["bytes"] = data.count; result["encodeSeconds"] = elapsed
    result["sourceFrameCount"] = frames.count; result["decodedFrameCount"] = CGImageSourceGetCount(source)
    result["fileSHA256"] = hash(data); result["decodedFrameSHA256"] = decodedHashes
    result["distinctDecodedColors"] = counts; result["rgbMSE"] = mse
    result["firstFrameSourceColors"] = mapping.count; result["sourceColorsMappingToMultipleOutputColors"] = multi
    result["maxOutputColorsForOneInputColor"] = mapping.values.map(\.count).max() ?? 0
    result["rowAgreementAtOffset"] = periods
    return result
}
let args = Array(CommandLine.arguments.dropFirst())
let folder = URL(fileURLWithPath:args.first(where:{ !$0.hasPrefix("--") }) ?? "test-media/imageio-investigation",isDirectory:true)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
let gray = Raster(512,64) { x,_ in [UInt8(x%256),UInt8(x%256),UInt8(x%256)] }
let ramp = Raster(512,96) { x,_ in [UInt8(x/2),UInt8(x/3),UInt8(x/4)] }
let red = Raster(512,96) { x,_ in [UInt8(64+x*191/511),UInt8(20+(x%4)*3),10] }
let blue = Raster(512,96) { x,_ in [10,UInt8(20+(x%4)*3),UInt8(64+x*191/511)] }
let cube = Raster(256,256) { x,y in [UInt8(x),UInt8(y),UInt8((x*3+y*5)%256)] }
let warmCube = Raster(256,256) { x,y in [UInt8(x),UInt8(y/4),UInt8(128+(x*3+y*5)%128)] }
let cubeTile = Raster(512,256) { x,y in [UInt8(x%256),UInt8(y),UInt8(((x%256)*3+y*5)%256)] }
let flat = Raster(128,64) { _,_ in [83,127,191] }
let colors: [[UInt8]] = (0..<16).map { (index: Int) -> [UInt8] in
    let r = UInt8(7+index*13), g = UInt8(11+index*7), b = UInt8(19+index*11)
    return [r,g,b]
}
let sixteen = Raster(256,64) { x,_ in colors[x/16] }
let patch: [Raster] = (0..<8).map { index in Raster(128,96) { x,y in
    x >= index*10 && x < index*10+8 && y >= 40 && y < 48 ? [255,0,0] : [20,90,140]
} }
if args.contains("--profile") {
    print("PROFILE_PID=\(ProcessInfo.processInfo.processIdentifier)")
    fflush(stdout)
    let big = Raster(1024,768) { x,y in [UInt8(x%256),UInt8(y%256),UInt8(((x*29 ^ y*131)+x/256*70+y/256*35)%256)] }
    let deadline = Date().addingTimeInterval(15)
    var i = 0
    while Date() < deadline {
        _ = try encode([big,big],to:folder.appendingPathComponent("profile-\(i%2).gif")); i += 1
    }
    print("Profile encode iterations: \(i)")
} else {
    let cases: [(String,[Raster])] = [
        ("flat",[flat]),("sixteen-colors",[sixteen]),("gray-ramp",[gray]),("rgb-ramp",[ramp]),
        ("rgb-ramp-repeat-encode",[ramp]),("rgb-ramp-identical-frames",[ramp,ramp,ramp]),
        ("red-alone",[red]),("blue-alone",[blue]),("red-then-blue",[red,blue]),("blue-then-red",[blue,red]),
        ("rgb-cube",[cube]),("rgb-cube-tiled",[cubeTile]),("warm-cube",[warmCube]),
        ("cube-then-warm",[cube,warmCube]),("warm-then-cube",[warmCube,cube]),
        ("cube-weighted",Array(repeating:cube,count:8)+[warmCube]),("moving-patch",patch)
    ]
    var samples = [[String:Any]]()
    for (name,frames) in cases {
        let result = try analyze(name,frames:frames,folder:folder); samples.append(result)
        let global = result["globalPalette"] as! [String:Any]
        let descriptors = result["frames"] as! [[String:Any]]
        print("\(name): global=\(global["entries"] ?? 0), locals=\(descriptors.filter { $0["localPalette"] != nil }.count), used=\(result["distinctDecodedColors"]!), multi-map=\(result["sourceColorsMappingToMultipleOutputColors"]!), MSE=\(result["rgbMSE"]!)")
    }
    let report: [String:Any] = ["os":ProcessInfo.processInfo.operatingSystemVersionString,
        "imageIOVersion":Bundle(identifier:"com.apple.ImageIO")?.infoDictionary?["CFBundleVersion"] ?? "unknown", "samples":samples]
    try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("results.json"))
    print("Results: \(folder.path)/results.json")
}
