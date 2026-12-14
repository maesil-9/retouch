// 별칭 레코드가 실제 파일로 풀리는지 본다 (DMG 배경 점검용)
import Foundation
let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
guard let bm = CFURLCreateBookmarkDataFromAliasRecord(kCFAllocatorDefault, data as CFData)?.takeRetainedValue() else {
    print("별칭을 북마크로 바꾸지 못함"); exit(1)
}
var stale = false
let url = try URL(resolvingBookmarkData: bm as Data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
print("별칭이 가리키는 곳: \(url.path)")
