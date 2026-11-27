import SwiftUI
import UniformTypeIdentifiers

struct HubView: View {
  @ObservedObject var hub: HubController
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var state: HubSnapshot { hub.snapshot }
  private var accent: Color { scheme == .dark ? Color(red: 0.68, green: 0.72, blue: 1) : Color(red: 0.29, green: 0.34, blue: 0.74) }
  private let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if !state.ready {
        ProgressView("正在连接…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if state.signedIn {
        dropZone
        if state.transferring { transferProgress }
        files
        if let text = state.clipText { clipboard(text) }
        if !hub.notice.isEmpty { notice }
      } else {
        signIn
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(.regularMaterial, in: shape)
    .overlay {
      shape.strokeBorder(
        LinearGradient(
          colors: [.white.opacity(scheme == .dark ? 0.22 : 0.80), .primary.opacity(0.10)],
          startPoint: .topLeading, endPoint: .bottomTrailing
        )
      )
      .allowsHitTesting(false)
    }
    .tint(accent)
  }

  private var header: some View {
    HStack(spacing: 9) {
      Image(systemName: "tray.and.arrow.up")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(accent)
        .frame(width: 32, height: 32)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
      Text("FileRelay HuB")
        .font(.system(size: 15, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      Spacer()
      if state.signedIn {
        HStack(spacing: 5) {
          Circle()
            .fill(state.online ? Color.green : Color.orange)
            .frame(width: 6, height: 6)
          Text(state.online ? "在线" : "未连接")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(.primary.opacity(0.05), in: Capsule())
        .help(state.status)
      }
      iconButton("xmark", label: "关闭 HuB", action: hub.dismiss)
    }
  }

  private var dropZone: some View {
    HStack(spacing: 11) {
      Image(systemName: hub.dropping ? "arrow.down.circle.fill" : "arrow.down.to.line")
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(accent)
        .frame(width: 37, height: 37)
        .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(hub.dropping ? "松开即可发送" : "拖入文件、图片或文字")
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(1)
        Button(action: hub.chooseFiles) {
          Text("选择文件").font(.system(size: 11, weight: .medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(accent)
        .disabled(!hub.canTransfer)
      }
      Spacer(minLength: 6)
      Button(action: hub.paste) {
        HStack(spacing: 6) {
          Image(systemName: "clipboard")
          Text("粘贴并发送")
          Text("⌘V").foregroundStyle(.secondary)
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
      }
      .buttonStyle(.plain)
      .disabled(!hub.canTransfer)
      .help("粘贴并发送（⌘V）")
    }
    .padding(11)
    .background(
      LinearGradient(
        colors: [accent.opacity(hub.dropping ? 0.22 : 0.11), accent.opacity(hub.dropping ? 0.13 : 0.045)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      ),
      in: RoundedRectangle(cornerRadius: 14)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 14)
        .strokeBorder(accent.opacity(hub.dropping ? 0.65 : 0.18))
        .allowsHitTesting(false)
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hub.dropping)
  }

  private var files: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("服务器文件")
          .font(.system(size: 12, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Text("\(state.files.count) 项").font(.system(size: 11)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 2)
      if state.files.isEmpty {
        VStack(spacing: 7) {
          Image(systemName: state.online ? "tray" : "wifi.slash").font(.system(size: 19))
          Text(state.online ? "暂无文件" : "等待服务器连接").font(.system(size: 12))
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(state.files) { file in
              fileRow(file)
              if file.id != state.files.last?.id { Divider().padding(.leading, 47) }
            }
          }
          .padding(.horizontal, 6)
        }
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
  }

  private func fileRow(_ file: HubFile) -> some View {
    let ext = (file.name as NSString).pathExtension.lowercased()
    let type = UTType(filenameExtension: ext)
    let isImage = ["png", "jpg", "jpeg", "heic", "gif", "tif", "tiff", "webp"].contains(ext)
      || type?.conforms(to: .image) == true
    let isArchive = ["zip", "gz", "rar", "7z"].contains(ext) || type?.conforms(to: .archive) == true
    let symbol = isImage ? "photo" : (isArchive ? "archivebox" : "doc.text")
    let color = isImage ? Color.teal : accent
    return HStack(spacing: 9) {
      Image(systemName: symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(color)
        .frame(width: 30, height: 31)
        .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(file.name)
          .font(.system(size: 12, weight: .medium))
          .lineLimit(1)
          .truncationMode(.middle)
        Text("\(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)) · \(file.device)")
          .font(.system(size: 10))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .help("\(file.name) · \(file.expiry.formatted(date: .abbreviated, time: .shortened)) 到期")
      Spacer(minLength: 0)
      if isImage {
        iconButton("document.on.document", label: "复制图片 \(file.name)") { hub.copyImage(file) }
          .disabled(!hub.canTransfer)
      }
      iconButton("arrow.down.to.line", label: "下载 \(file.name)") { hub.save(file) }
        .disabled(!hub.canTransfer)
    }
    .padding(.vertical, 6)
  }

  private func clipboard(_ text: String) -> some View {
    HStack(alignment: .top, spacing: 9) {
      Image(systemName: "text.alignleft")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(accent)
        .frame(width: 23, height: 22)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(state.clipDevice.map { "剪贴板 · \($0)" } ?? "剪贴板")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Text(text.isEmpty ? "空文本" : text)
          .font(.system(size: 12))
          .lineLimit(2)
          .textSelection(.enabled)
      }
      Spacer(minLength: 0)
      iconButton("document.on.document", label: "复制服务器文本", action: hub.copyText)
        .disabled(!hub.canTransfer)
    }
    .padding(9)
    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
  }

  private var transferProgress: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(state.transferLabel).font(.caption).lineLimit(1)
      if let progress = state.progress {
        ProgressView(value: min(1, max(0, progress)))
      } else {
        ProgressView()
      }
    }
  }

  private var notice: some View {
    Label(hub.notice, systemImage: hub.noticeIsError ? "exclamationmark.circle" : "checkmark.circle")
      .foregroundStyle(hub.noticeIsError ? Color.red : Color.secondary)
      .font(.caption)
      .lineLimit(2)
      .help(hub.notice)
  }

  private var signIn: some View {
    VStack(spacing: 11) {
      Image(systemName: "arrow.left.arrow.right")
        .font(.system(size: 24, weight: .medium))
        .foregroundStyle(accent)
        .frame(width: 56, height: 56)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 17))
      Text("登录后即可在设备间传输").font(.system(size: 14, weight: .medium))
      Button("打开 FileRelay", action: hub.showMain).buttonStyle(.borderedProminent)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .medium))
        .frame(width: 26, height: 25)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .accessibilityLabel(label)
    .help(label)
  }
}
