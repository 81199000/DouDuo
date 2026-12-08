import SwiftUI
import UIKit

/// 我们的官方抖音号（關於页用）。抖多 / 果多 / 音多三个 App 同一份，改资料只改这里。
enum ODDouyinAccount {
    static let name = "無為"
    static let id = "102071606"
    static let uid = "59242987601"
    static let secUID = "MS4wLjABAAAAngpQC5c8sepqe-05JX9zV8agpTy34e9rOeLOLUGIWZQ"
    static let slogan = "使用教程、新功能都先在这里发"

    static var appURL: URL { URL(string: "snssdk1128://user/profile/\(uid)")! }
    static var webURL: URL { URL(string: "https://www.douyin.com/user/\(secUID)")! }

    /// 先拉起抖音 App 的主页，没装抖音就打开网页版主页。
    @MainActor static func open() {
        UIApplication.shared.open(appURL, options: [:]) { ok in
            if !ok { UIApplication.shared.open(webURL) }
        }
    }
}

/// 關於页里的抖音卡：抖音色图标 + 名字 + 抖音号 + 「去关注」，点整行跳我们抖音；长按复制抖音号。
struct ODDouyinAccountRow: View {
    var titleColor: Color = .primary
    var subtitleColor: Color = .secondary
    @State private var copied = false

    var body: some View {
        Button { ODDouyinAccount.open() } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black)
                    Image(systemName: "music.note").font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(Color(red: 0.15, green: 0.95, blue: 0.93)).offset(x: -1, y: -1)
                    Image(systemName: "music.note").font(.system(size: 16, weight: .heavy))
                        .foregroundStyle(Color(red: 1.0, green: 0.17, blue: 0.33)).offset(x: 1, y: 1).blendMode(.screen)
                }
                .frame(width: 29, height: 29)
                VStack(alignment: .leading, spacing: 2) {
                    Text("抖音 · \(ODDouyinAccount.name)").font(.body).foregroundStyle(titleColor)
                    Text(copied ? "抖音号已复制" : "抖音号 \(ODDouyinAccount.id) · \(ODDouyinAccount.slogan)")
                        .font(.footnote).foregroundStyle(subtitleColor).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("去关注").font(.footnote.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(Color(red: 1.0, green: 0.17, blue: 0.33), in: Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("复制抖音号", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = ODDouyinAccount.id
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            Button("打开网页版", systemImage: "safari") { UIApplication.shared.open(ODDouyinAccount.webURL) }
        }
        .accessibilityIdentifier("about.douyin")
    }
}
