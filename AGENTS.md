# longBlog 本机 IPA 交付约定

每次编译成功并验签后，只将默认版本的真机 IPA 复制到 iCloud 云盘的「共享文件夹」根目录（`~/Library/Mobile Documents/com~apple~CloudDocs/共享文件夹/`）。纯 Objective-C 包（-objc）、交互模拟器包和自动测试模拟器包均留在本地构建目录，不放入共享文件夹。

从包内 Info.plist 读取版本号和构建号，统一命名为 `longBlog-<版本号>-build<构建号>.ipa`，例如 `longBlog-3.0.0-build92.ipa`。同版本同构建号的不同包追加区分后缀，如原提交短号或序号。不得覆盖已有的不同文件，复制后校验内容。历史目录中的 IPA 同样遵循此命名规则。
