import Foundation

enum JSONLLines {
  // Splits the raw buffer, because splitting Data directly is about 10 times slower.
  // Returns false when the file has no non-empty line.
  @discardableResult
  static func forEach(in fileData: Data, _ body: (Data) -> Void) -> Bool {
    fileData.withUnsafeBytes { rawBytes in
      var hasLines = false
      for line in rawBytes.split(separator: UInt8(ascii: "\n")) {
        hasLines = true
        body(Data(UnsafeRawBufferPointer(rebasing: line)))
      }
      return hasLines
    }
  }
}
