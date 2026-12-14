import AppKit
import CoreGraphics

// 실행: xcrun swift app/icon.swift <출력 PNG 경로>
guard CommandLine.arguments.count == 2 else {
    fatalError("출력 PNG 경로를 지정하세요")
}
let size = 1024
let space = CGColorSpaceCreateDeviceRGB()
guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: size * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("아이콘 캔버스를 만들 수 없습니다")
}
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
context.saveGState()
context.addPath(shape); context.clip()
let colors = [CGColor(red: 27/255, green: 31/255, blue: 94/255, alpha: 1),
              CGColor(red: 123/255, green: 63/255, blue: 228/255, alpha: 1)]
let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 100, y: 924), end: CGPoint(x: 924, y: 100), options: [])
// 클리핑된 경계선의 흐린 그림자로 안쪽 가장자리를 살짝 어둡게 한다.
context.setShadow(offset: CGSize(width: 0, height: -8), blur: 24,
                  color: CGColor(gray: 0, alpha: 0.28))
context.addPath(shape); context.setStrokeColor(CGColor(gray: 0, alpha: 0.16))
context.setLineWidth(5); context.strokePath()
context.restoreGState()
context.setFillColor(CGColor(gray: 1, alpha: 1))
let heights: [CGFloat] = [150, 280, 420, 280, 150]
for (index, height) in heights.enumerated() {
    let bar = CGRect(x: 512 + CGFloat(index - 2) * 94 - 29, y: 512 - height / 2, width: 58, height: height)
    context.addPath(CGPath(roundedRect: bar, cornerWidth: 29, cornerHeight: 29, transform: nil))
    context.fillPath()
}
guard let image = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
    fatalError("PNG를 만들 수 없습니다")
}
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
