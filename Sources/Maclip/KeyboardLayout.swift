import Carbon
import Foundation

/// Resolves virtual key codes through the CURRENT keyboard layout instead of
/// hard-coding ANSI positions (0x09 is only "V" on QWERTY).
enum KeyboardLayout {

    /// Virtual key code that types `character` under the current keyboard
    /// layout (unshifted), or nil when the layout has no such key.
    static func keyCode(for character: Character) -> CGKeyCode? {
        // The LAYOUT input source always carries key-layout data; the current
        // INPUT METHOD (e.g. a Pinyin IME) often has none — resolving through
        // it would break ⌘V for non-Latin input sources. Fall back to the
        // input method only if the layout source is unavailable.
        guard let source = (TISCopyCurrentKeyboardLayoutInputSource()
                ?? TISCopyCurrentKeyboardInputSource())?.takeRetainedValue(),
              let layoutDataPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(layoutDataPtr).takeUnretainedValue() as Data
        let target = Character(String(character).lowercased())

        var deadKey: UInt32 = 0
        for code: UInt32 in 0..<128 {
            var chars = [UniChar](repeating: 0, count: 4)
            var length: Int = 0
            let err = data.withUnsafeBytes { ptr in
                UCKeyTranslate(
                    ptr.bindMemory(to: UCKeyboardLayout.self).baseAddress!,
                    UInt16(code),
                    UInt16(kUCKeyActionDisplay),
                    0,
                    UInt32(LMGetKbdType()),
                    UInt32(kUCKeyTranslateNoDeadKeysBit),
                    &deadKey,
                    chars.count,
                    &length,
                    &chars
                )
            }
            guard err == noErr, length == 1, let scalar = Unicode.Scalar(chars[0]) else { continue }
            if Character(scalar) == target {
                return CGKeyCode(code)
            }
        }
        return nil
    }
}
