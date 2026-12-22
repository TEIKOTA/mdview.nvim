// 見出しの文字を透明な背景の PNG に描く（CoreText）。mdview.nvim から呼ぶ。
// 標準入力に 1 行 1 件の TSV:
//   出力先 \t 文字 \t 字の族 \t 補う字の族 \t 色(RRGGBB) \t 倍率 \t 1マス幅px \t 1マス高px \t 桁数 \t 行数
// 1 件ごとに「ok\t出力先」か「err\t出力先\t理由」を標準出力に書く。
// 字の族（例 JetBrains Mono）を Bold にし、無い字（日本語）は補う字の族（例 Hiragino Sans）の W6 で描く。
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

func boldFont(family: String, size: CGFloat) -> CTFont {
  let desc = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
  let base = CTFontCreateWithFontDescriptor(desc, size, nil)
  return CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base
}

func makeFont(family: String, fallback: String, size: CGFloat) -> CTFont {
  let primary = boldFont(family: family, size: size)
  // 日本語は補う族の太い字。Hiragino Sans は W6 を名指しする（traitBold だと W7 以上になることがある）
  var cascade: [CTFontDescriptor] = []
  if fallback == "Hiragino Sans" {
    cascade.append(CTFontDescriptorCreateWithNameAndSize("HiraginoSans-W6" as CFString, size))
  } else {
    cascade.append(CTFontCopyFontDescriptor(boldFont(family: fallback, size: size)))
  }
  let attrs = [kCTFontCascadeListAttribute: cascade] as CFDictionary
  let desc = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(primary), attrs)
  return CTFontCreateWithFontDescriptor(desc, size, nil)
}

func color(_ hex: String) -> CGColor {
  let v = UInt32(hex, radix: 16) ?? 0xFFFFFF
  return CGColor(
    srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
    blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

func render(_ f: [String]) -> String? {
  guard f.count >= 10, let scale = Double(f[5]), let cw = Double(f[6]), let ch = Double(f[7]),
    let cols = Int(f[8]), let rows = Int(f[9])
  else { return "bad input" }
  let (out, text, family, fallback, hex) = (f[0], f[1], f[2], f[3], f[4])
  let W = Int((Double(cols) * cw).rounded()), H = Int((Double(rows) * ch).rounded())
  // 字の大きさ: 半角 1 字の送りが「倍率 × 1マス幅」になる大きさ。ただし行の高さに収める
  let probe = makeFont(family: family, fallback: fallback, size: 100)
  var glyph: CGGlyph = 0
  var ch0: UniChar = 0x4D  // "M"
  CTFontGetGlyphsForCharacters(probe, &ch0, &glyph, 1)
  var adv = CGSize.zero
  CTFontGetAdvancesForGlyphs(probe, .horizontal, &glyph, &adv, 1)
  let per100 = adv.width > 0 ? adv.width : 60
  let lineH100 = CTFontGetAscent(probe) + CTFontGetDescent(probe)
  var size = CGFloat(scale * cw) * 100 / per100
  size = min(size, CGFloat(Double(H) * 0.92) * 100 / lineH100)
  let font = makeFont(family: family, fallback: fallback, size: size)
  let str = CFAttributedStringCreate(
    nil, text as CFString,
    [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color(hex)] as CFDictionary)!
  let line = CTLineCreateWithAttributedString(str)
  guard
    let ctx = CGContext(
      data: nil, width: max(W, 1), height: max(H, 1), bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return "no context" }
  ctx.clear(CGRect(x: 0, y: 0, width: W, height: H))
  ctx.setShouldAntialias(true)
  ctx.setShouldSmoothFonts(false)
  let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
  // 縦は行の中央に置く
  let baseline = (CGFloat(H) - (ascent + descent)) / 2 + descent
  ctx.textPosition = CGPoint(x: 0, y: baseline)
  CTLineDraw(line, ctx)
  guard let img = ctx.makeImage(),
    let dst = CGImageDestinationCreateWithURL(
      URL(fileURLWithPath: out + ".part") as CFURL, UTType.png.identifier as CFString, 1, nil)
  else { return "no image" }
  CGImageDestinationAddImage(dst, img, nil)
  if !CGImageDestinationFinalize(dst) { return "write failed" }
  if rename(out + ".part", out) != 0 { return "rename failed" }
  return nil
}

while let l = readLine(strippingNewline: true) {
  if l.isEmpty { continue }
  let f = l.components(separatedBy: "\t")
  if let err = render(f) {
    print("err\t\(f.first ?? "")\t\(err)")
  } else {
    print("ok\t\(f[0])")
  }
  fflush(stdout)
}
