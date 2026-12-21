# Moda Hub 第一批共享基础能力

## 仓库承载决策

本 PR 只扩展 `ModaKit` 的可复用共享 SDK，新增 `ModaHub` SwiftPM library target。独立的 `modahub` 仓库将承载 Moda Hub App、SwiftUI 外壳、目录页面、最终 logo、App 图标和安装流程编排。四个现有产品仓库与官网发布配置均未修改。

## 协议字段

Moda Release Protocol v1 使用 `schemaVersion` 表示协议版本，当前版本为 `1.0`。协议包含以下模型。

- `ProductDescriptor` 记录稳定的 `productId`、`bundleId`、展示信息、支持架构和可用性。`productId` 由目录分配，不从仓库 slug 推导。
- `Installation` 记录 `bundleId`、应用路径、版本、build、架构、代码签名状态、notarization 状态、签名标识和 Team ID。
- `ReleaseManifest` 记录产品、版本、build、发布时间、说明和 `Artifact` 列表。
- `Artifact` 记录下载 URL、SHA-256、大小、架构和签名状态。
- `UpdateOperation` 记录来源版本、目标版本、唯一 `updateOwner`、`UpdateOperationLock`、阶段和错误。
- `HistoryEvent` 记录目录刷新、发现和更新过程。
- `EntitlementSnapshot` 预留产品权益快照，第一批不会引入账户或计费行为。

兼容策略允许同一主版本中的增量小版本字段，未知字段由解码器忽略。未来同主版本索引会在验签原始 payload 后再解码，避免旧 Hub 因为丢弃新字段而无法验证签名。主版本变化会在进入目录前拒绝。索引 payload 还携带签名的单调 `sequence`，已接受 sequence 会通过独立原子 sidecar 持久化，网络和缓存路径都会拒绝回退。缓存 envelope 已验签时，即使 mutable `acceptedSequence` 元数据不一致，也会恢复 document.sequence 作为 replay floor。已有缓存但 sidecar 缺失、读取失败、格式错误或与缓存 document.sequence 不一致时会 fail closed，只有缓存和 sidecar 都不存在的全新安装才允许 bootstrap。

## 签名索引和热加载目录

`ProductIndexStore` 接受可注入的 `ProductIndexSource`、`ProductIndexCache` 和可信公钥集合。默认 URL 源使用重新验证的网络请求，本地 fixture 可以直接使用 `DataProductIndexSource`。签名算法使用 Ed25519，签名消息绑定 schema 版本、`keyId` 和完整 canonical JSON payload。

刷新成功后只缓存已验签的 envelope。新网络 sequence 会先写独立 replay floor，再原子写 envelope，后者失败时不会把网络结果报告为可持久化成功，bootstrap 的 sidecar 写失败同样拒绝成功。`generatedAt`、缓存 TTL 和显式 `ProductIndexOfflinePolicy` 共同决定是否允许缓存回退，网络失败时读取并再次验签最后一份缓存，缓存不存在、损坏、过期或验签失败都会继续抛错。刷新后的新 `ProductDescriptor` 会直接出现在 `ProductIndexDocument.products` 中，Hub 无需升级即可加载新目录项。允许 stale 的离线策略也会拒绝未来时间戳，调用方可以依据 `cachedAt` 展示陈旧提示。

`SparkleAppcastManifestAdapter` 只提供现有 Sparkle appcast 到部分 `ReleaseManifest` 的兼容映射。当前 appcast 不会被当作完整 Moda Release Protocol manifest。

## 本机产品发现

`InstalledProductDiscoverer` 从应用包的 `CFBundleIdentifier`、`CFBundleShortVersionString`、`CFBundleVersion` 和可执行文件读取身份。产品目录只能通过显式的 bundle ID 到 `productId` 映射关联安装项，未知应用会保留 `productId == nil`。默认发现路径包含 `/Applications` 和用户的 `Applications` 目录，测试和未来 Hub 可以注入路径、架构读取器、签名检查器和时钟。

当前本机产品的协议状态可以显式表达为 `arm64`、`selfSigned` 和 `unnotarized`。系统检查器通过 `lipo`、`codesign` 和 `spctl` 读取信息，先检查 `spctl` 退出码，再解析结构化 `source` 字段，区分 `notarized`、`unnotarized`、`rejected`、`toolUnavailable` 和 `unknown`。测试使用注入实现，不依赖真实产品安装。

## 更新并发边界

`ModaUpdateOperationLock` 使用内核持有的独占文件描述符，进程退出时会自动释放。每次操作同时记录唯一 `updateOwner` 和 token，释放时要求匹配完整 lease。`UpdateCenter` 捕获取得 lease 的 lock 实例，即使之后替换 `operationLock` 也会由原实例释放。可取消的 `available`、`downloading`、`extracting` 和 `ready` dismiss 路径会释放 lease，`installing` 已交给 Sparkle 后明确不可取消，保持锁直到 Sparkle 完成或失败。Hub 与 Sparkle 集成时应配置同一路径。完整安装器和 Hub 侧更新编排仍留在独立 App 仓库。

## 暂未实现

- 完整 DMG 或其他安装器
- 账户、权益服务和计费
- 模板、素材、插件和团队能力
- Moda Hub SwiftUI App、目录页面和最终图标资产
- 官网 CDN 或发布配置接入

## 验证结果

本批开发只运行了改动相关的定向测试。

```text
swift test --filter ModaHubTests
5 tests passed
```

测试覆盖协议 round-trip、主版本拒绝、未来小版本验签、签名篡改拒绝、sequence 回退和重启回退、过期缓存与显式离线策略、热加载新产品、缓存篡改拒绝、entitlement schema 校验、envelope／document 版本一致性、结构化 `spctl` 输出、本机产品发现字段和 Hub／Sparkle 更新锁互斥。
