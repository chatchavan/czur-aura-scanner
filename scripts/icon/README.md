# App icon sources

- `scan-line.svg`, `book-open-text.svg`: [Lucide](https://lucide.dev) icons, lucide-static v1.87.0, ISC license
  (`LUCIDE-LICENSE`). Taken unchanged from the npm package.
- `../make-icon.swift` composes them (scan-line frame, book-open-text inside, the scan line on top) in white on a
  dark-blue macOS tile with the same light gradient as SnapScan's icon, and writes `../AppIcon.icns`:

```bash
swift scripts/make-icon.swift scripts/AppIcon.icns [preview.png]
```
