import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "iphone")
                .font(.system(size: 56))
            Text("你好，微看世界")
                .font(.title2.bold())
            Text("这是用 GitHub 的 Mac 构建服务打包的 iOS 应用。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

#Preview {
    ContentView()
}
