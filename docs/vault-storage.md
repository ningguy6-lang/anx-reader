# 选择加密同步的云存储

打开「设置 → 同步」，在「云存储服务」中选择一项。已经连接过的设备先点「更换存储或凭据」。一次只连接一个位置。

| 服务 | 需要填写的内容 |
| --- | --- |
| WebDAV | HTTPS 目录地址、用户名和应用专用密码 |
| Amazon S3 | 已有存储桶名称、桶所在区域、Access Key ID 和 Secret Access Key。临时凭据还需 Session Token |
| 兼容 S3 的存储 | HTTPS 服务端点、桶名、签名区域和密钥。端点可带端口，桶名单独填写。例如 MinIO 可用路径样式，按服务要求切换到虚拟主机样式 |
| [Cloudflare R2](https://developers.cloudflare.com/r2/api/s3/api/) | 32 位账户 ID、桶名和 S3 访问密钥。应用自动使用默认端点和 `auto` 区域。指定管辖区的端点可通过「兼容 S3 的存储」填写 |
| [Backblaze B2](https://www.backblaze.com/docs/cloud-storage-call-the-s3-compatible-api) | 桶名、区域、keyID 和 applicationKey。可从 S3 端点中找到区域，如 `us-west-004` |
| [Azure Blob Storage](https://learn.microsoft.com/en-us/rest/api/storageservices/create-service-sas) | 账户名或 HTTPS Blob 服务端点、已有容器名和容器 SAS 令牌。令牌框填写问号后的参数，勿粘贴完整链接 |

## 首次连接

1. 为书库准备专用位置。对象存储可选填目录前缀，例如 `个人/书库`。应用会在其下使用 `anx-vault-v1/`。请授权列举、读取和写入，并允许清理该目录下 `probe-*/test` 形式的隔离测试对象。应用不会创建存储桶或容器。
2. 单独设置并确认书库加密密码。其他设备填写同一个位置、前缀和加密密码。打开「在此设备上记住密码」后，系统安全存储会保留派生密钥和加密的访问凭据。临时凭据到期后需要更新。
3. 点「立即同步」。先同步书架、封面、笔记和阅读进度。每本原书以单个加密对象上传，需符合服务的单次上传大小限制。改书名或换封面无需重传原书。下载中断后重新打开书籍即可继续，无法校验续传位置时会从头下载。

## 换云存储

先从旧存储下载仅保存在云端的原书。点「更换存储或凭据」，填好新设置后点「验证并切换存储」。验证成功后本机书库会与新位置合并。旧云端数据不会被自动搬运或删除。若验证失败，可点「取消切换」返回原连接。

兼容 S3 的服务需要支持 [SigV4](https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html)、ListObjectsV2 以及单次 PUT。大文件通过 HTTPS 使用 `UNSIGNED-PAYLOAD`，保险库会读回校验密文。若服务器不支持可靠的条件写入，保险库会用单独的变更分支保存新版本。
