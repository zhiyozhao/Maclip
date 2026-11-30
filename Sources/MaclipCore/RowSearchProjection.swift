import Foundation

/// Collapse display whitespace only after matching the untouched source.
/// Preserve selected unit offsets and the original 64KiB reading boundary.
package struct RowSearchProjection {
    package let text: String
    package let ranges: [NSRange]

    package init(source: String, ranges: [NSRange], isCancelled: () -> Bool = { false }) {
        var output = ""
        var mapped: [NSRange] = []
        var sourceOffset = 0
        var displayOffset = 0
        var hitIndex = 0
        var pendingSpace = false
        for (index, character) in source.enumerated() {
            if index & 255 == 0, isCancelled() { break }
            let length = character.utf16.count
            defer { sourceOffset += length }
            if character.isWhitespace {
                if !output.isEmpty { pendingSpace = true }
                continue
            }
            if pendingSpace { output += " "; displayOffset += 1; pendingSpace = false }
            while hitIndex < ranges.count && NSMaxRange(ranges[hitIndex]) <= sourceOffset { hitIndex += 1 }
            if hitIndex < ranges.count, ranges[hitIndex].location < sourceOffset + length {
                mapped.append(NSRange(location: displayOffset, length: length))
            }
            output.append(character)
            displayOffset += length
        }
        self.text = output
        self.ranges = SearchHighlight.merged(mapped)
    }
}
