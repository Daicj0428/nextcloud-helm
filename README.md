# nextcloud Helm Chart

一个用于在 Kubernetes 上部署 Nextcloud 协作平台的完整 Helm v3 Chart，包含 Nextcloud 应用及其配套的数据库、缓存集群、在线文档服务和可选的基础设施组件。

## 包含组件

| 组件 | 说明 |
| --- | --- |
| Nextcloud | Apache + PHP 镜像；数据放在 RWX PVC 的 `html / data / config` 三个子目录；支持自动安装，安装完成后由 hook Job 用 `occ` 写入 Redis Cluster、memcache 等配置，并尝试配置 OnlyOffice 连接器 |
| MySQL 5.7 一主一从 | 原生复制；主从建立由 Helm hook Job 自动完成，可重复执行（幂等） |
| Redis Cluster | 默认 6 节点 = 3 主 3 从；init hook Job 自动组建集群 |
| OnlyOffice Document Server | 单副本，5 个独立 PVC（data / logs / db / rabbitmq / redis），JWT 签名；浏览器直连的 NodePort 服务 |
| NFS Subdir External Provisioner + StorageClass | 可选，默认关闭；集群没有可用 SC 时可开启由 chart 创建 |
| ResourceQuota / LimitRange | 可选，默认开启 |
| 测试 Pod | `helm test` 请求 Nextcloud Service 的 `/status.php` 验证连通性 |

## 目录结构

```
nextcloud-helm/
├── Chart.yaml
├── values.yaml                          # 全部可调参数
├── .helmignore
├── files/
│   └── replicate.sh                     # MySQL 主从复制脚本（由 hook Job 执行）
├── templates/
│   ├── _helpers.tpl                     # 命名 / 标签 / 镜像 / StorageClass 等模板函数
│   ├── NOTES.txt                        # 安装后输出的访问方式与组件状态
│   ├── resource-quota.yaml
│   ├── limit-range.yaml
│   ├── nextcloud-data-pvc.yaml          # Nextcloud 数据 PVC（RWX）
│   ├── nfs-provisioner/
│   │   ├── rbac.yaml
│   │   ├── deployment.yaml
│   │   └── storageclass.yaml
│   ├── mysql/
│   │   ├── secret.yaml
│   │   ├── master.yaml                  # StatefulSet + Service
│   │   ├── slave.yaml                   # StatefulSet + Service
│   │   └── replication-job.yaml         # 复制配置 hook Job
│   ├── redis/
│   │   ├── configmap.yaml
│   │   ├── statefulset.yaml
│   │   ├── service.yaml
│   │   └── init-job.yaml                # 集群初始化 hook Job
│   ├── nextcloud/
│   │   ├── config.yaml
│   │   ├── deployment.yaml
│   │   ├── service.yaml
│   │   ├── ingress.yaml                 # 默认关闭
│   │   └── cluster-config-job.yaml      # 安装后配置 hook Job
│   ├── onlyoffice/
│   │   ├── configmap.yaml
│   │   ├── pvc.yaml
│   │   ├── deployment.yaml
│   │   └── service.yaml
│   └── tests/
│       └── test-connection.yaml
└── README.md
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| Kubernetes | ≥ 1.19（Ingress 使用 `networking.k8s.io/v1`）；StatefulSet 的 PVC 自动回收（`persistentVolumeClaimRetentionPolicy`）需集群支持，不支持时该字段不生效，卸载后需手动删除 PVC |
| Helm | ≥ 3.8 |
| StorageClass | 默认 `csi-cephfs-sc`（CephFS CSI），可用 `storageClassName` 全局覆盖；集群没有可用 SC 时可用 `--set nfsProvisioner.enabled=true` 由 chart 创建 NFS SC，或指定其他 SC |
| 集群级权限 | 默认会创建 ClusterRole / ClusterRoleBinding / StorageClass（仅当 `nfsProvisioner.enabled=true`）；只装应用保持默认 `false` 即可 |

## 安装

```bash
# 1. 校验（不需要集群）
helm lint ./nextcloud-helm
helm template nextcloud ./nextcloud-helm -n nextcloud > /tmp/nextcloud.yaml

# 2. 安装（自动创建命名空间）
helm install nextcloud ./nextcloud-helm -n nextcloud --create-namespace

# 3. 查看状态并运行连通性测试
kubectl -n nextcloud get pods,pvc,svc
helm test nextcloud -n nextcloud
```

使用集群已有的 CephFS StorageClass：

```bash
helm install nextcloud ./nextcloud-helm -n nextcloud --create-namespace \
  --set storageClassName=csi-cephfs-sc
```

Chart 默认使用官方镜像地址（`docker.io/library/...`、`docker.io/onlyoffice/documentserver` 等）。
使用私有 Harbor 镜像时，用 `values-harbor.yaml` 覆盖全部镜像：

```bash
helm install nextcloud ./nextcloud-helm -n nextcloud --create-namespace \
  -f ./nextcloud-helm/values-harbor.yaml
```

**release 名不是 `nextcloud` 时**，资源名会变成 `<release>-nextcloud-...`，
例如 `helm install cloud ./nextcloud-helm -n nextcloud` 得到 `cloud-nextcloud-mysql-master`。
如需固定名称，设置 `--set fullnameOverride=nextcloud`。

### 初始化与访问

默认 `nextcloud.autoInstall.enabled=true`：安装完成后 Pod 自动执行 `occ maintenance:install`
（等待 MySQL 就绪后），管理员账号与密码由以下参数指定（**请在生产环境覆盖默认值**）：

| 参数 | 默认值 |
| --- | --- |
| `nextcloud.autoInstall.adminUser` | `admin` |
| `nextcloud.autoInstall.adminPassword` | `CHANGE_ME_ADMIN_PASSWORD` |
| `nextcloud.autoInstall.trustedDomains` | `nextcloud.example.com`, `localhost` |

不带 Ingress 时默认是 NodePort 服务：

```
http://<任意节点 IP>:32048
```

改为 ClusterIP + Ingress：

```bash
helm upgrade nextcloud ./nextcloud-helm -n nextcloud \
  --set nextcloud.service.type=ClusterIP \
  --set nextcloud.ingress.enabled=true \
  --set nextcloud.ingress.host=cloud.example.com \
  --set nextcloud.ingress.className=nginx \
  --set nextcloud.ingress.tls.enabled=true
```

如需关闭自动安装、改走 Web 安装向导，设置 `--set nextcloud.autoInstall.enabled=false`，然后在浏览器填写下表（数据库密码取自 Secret）：

| 字段 | 值 |
| --- | --- |
| 数据库类型 | MySQL/MariaDB |
| 数据库主机 | `nextcloud-mysql-master:3306` |
| 数据库名 | `nextcloud` |
| 数据库用户 | `nextcloud` |
| 数据库密码 | `kubectl -n nextcloud get secret nextcloud-mysql -o jsonpath='{.data.password}' \| base64 -d` |

关闭自动安装时，Redis Cluster 配置也需在安装完成之后手动写入（参考下一节“安装后的配置”）。

## 主要参数

完整列表见 [`values.yaml`](values.yaml)（每个键都有中文注释）。

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `storageClassName` | `csi-cephfs-sc` | 全局 SC（默认 CephFS CSI）；组件内 `persistence.storageClassName` 可覆盖 |
| `resourceQuota.enabled` | `true` | 命名空间资源配额 |
| `limitRange.enabled` | `true` | 容器默认 requests/limits |
| `nfsProvisioner.enabled` | `false` | 集群已有 SC 时保持关闭 |
| `nfsProvisioner.nfs.server` / `.path` | `nfs.example.com` / `/data/nfs-sc` | NFS 服务端导出目录 |
| `nfsProvisioner.storageClass.name` | `nfs-client` | chart 自建 SC 名称（`nfsProvisioner.enabled=true` 时生效） |
| `mysql.image.tag` | `5.7` | |
| `mysql.auth.rootPassword` | `CHANGE_ME_ROOT_PASSWORD` | 生产务必覆盖 |
| `mysql.auth.rootHost` | `%` | root 允许来源；hook Job 需从独立 Pod 以 root 连接 |
| `mysql.auth.database` / `username` / `password` | `nextcloud` / `nextcloud` / `CHANGE_ME_APP_PASSWORD` | |
| `mysql.replication.enabled` | `true` | 关闭后不创建复制 hook Job |
| `mysql.replication.username` / `password` | `slave` / `CHANGE_ME_REPLICATION_PASSWORD` | 复制账号 |
| `mysql.master.persistence.size` | `10Gi` | |
| `mysql.slave.persistence.size` | `10Gi` | |
| `redis.enabled` | `true` | |
| `redis.image` | `docker.io/library/redis:7-alpine` | Redis 7 集群模式（支持主机名寻址） |
| `redis.replicas` | `6` | 节点总数，须为 `replicasPerMaster + 1` 的整数倍 |
| `redis.cluster.replicasPerMaster` | `1` | 每主节点从节点数（6 节点 = 3 主 3 从） |
| `redis.cluster.useHostnameAddresses` | `true` | 用 Pod 主机名建集群（需 Redis 7.0+），Pod 重建换 IP 不影响集群 |
| `redis.auth.password` | `CHANGE_ME_REDIS_PASSWORD` | |
| `redis.persistence.size` | `1Gi` | |
| `nextcloud.image.repository` / `.tag` | `docker.io/library/nextcloud` / `31-apache` | |
| `nextcloud.autoInstall.enabled` | `true` | 首次启动自动执行 occ 安装 |
| `nextcloud.clusterConfigJob.enabled` | `true` | 安装完成后写入 Redis Cluster / OnlyOffice 配置 |
| `nextcloud.probes.enabled` | `false` | 首次安装 rsync 很慢，默认关闭探针；存储性能正常后可打开 |
| `nextcloud.phpConfig` | 见 values | 挂载为 `/usr/local/etc/php/conf.d/nextcloud.ini` |
| `nextcloud.persistence.size` | `10Gi` | RWX |
| `nextcloud.service.type` / `.nodePort` | `NodePort` / `32048` | |
| `onlyoffice.enabled` | `true` | |
| `onlyoffice.image` | `docker.io/onlyoffice/documentserver:8.2.2` | |
| `onlyoffice.jwt.enabled` / `.secret` | `true` / 空 | 留空时首次安装自动生成 32 位随机密钥，升级时复用不轮换 |
| `onlyoffice.browserUrl` | 空 | 浏览器访问的 OnlyOffice 地址；留空则由管理员在连接器设置中填写，Job 不改动已有 `DocumentServerUrl` |
| `onlyoffice.service.nodePort.enabled` / `.port` | `true` / `32049` | 浏览器需直连 OnlyOffice |
| `onlyoffice.probes.enabled` | `true` | 含 startupProbe（最多 10 分钟） |

所有组件的 `persistence.existingClaim` 都可以填入集群中已有的 PVC。

## 安装后的配置

`cluster-config` hook Job 在每次 `helm install / upgrade` 后运行，完成以下操作（Nextcloud 镜像需先安装好）：

1. 等待 Nextcloud 安装完成（`occ status` 返回 `installed:true`）；
2. 写入 `memcache.local=APCu`、`memcache.distributed=Redis`、`memcache.locking=Redis`、`filelocking.enabled=true`；
3. 写入 Redis Cluster 配置 `redis.cluster = { seeds: [...], password: ... }`（嵌套数组，Nextcloud 31 只认这个格式；不要用 `occ config:system:set redis.cluster.seeds` 写，否则会变成扁平点号键）；
4. 验证 PHP 能实际连接 Redis Cluster（写入并读取 `helm-probe`）；
5. 若启用了 OnlyOffice：镜像内没有 `onlyoffice` 应用时会先尝试 `occ app:install onlyoffice`（需要应用商店网络）；随后启用 `onlyoffice` 应用并写入 `DocumentServerInternalUrl`（集群内 OnlyOffice 地址）、`StorageUrl`（集群内 Nextcloud 地址）、`jwt_secret`、`jwt_header`；`DocumentServerUrl` 仅在 `onlyoffice.browserUrl` 非空时写入。安装失败时只记录告警，不使 Job 失败。同时把 `nextcloud.fullname.<ns>.svc.cluster.local` 和 `...-onlyoffice.<ns>.svc.cluster.local` 加入 `trusted_domains`，避免 OnlyOffice 下载文件时报 Trusted domain error。

手动检查：

```bash
kubectl -n nextcloud exec deploy/nextcloud -- occ status
kubectl -n nextcloud exec deploy/nextcloud -- php -r '
  include "/var/www/html/config/config.php";
  $c = $CONFIG["redis.cluster"];
  $rc = new RedisCluster(null, $c["seeds"], 1.5, 1.5, true, $c["password"]);
  echo $rc->ping(), PHP_EOL;'
```

## Redis Cluster 说明

- 默认 6 个 Pod（StatefulSet，每 Pod 一个独立 RWO PVC），`redis-cluster-init` hook Job 等待全部节点可连接后执行 `redis-cli --cluster create`；集群已存在（`cluster_state:ok`）时直接跳过，`helm upgrade` 安全。
- 默认 Redis 7 且 `useHostnameAddresses=true`，集群内用 Pod 主机名寻址，Pod 重建换 IP 后集群可自动恢复。若自行改回 Redis 6.2 或 `useHostnameAddresses=false`，则按 Pod IP 建集群，Pod 重建换 IP 后节点表会失效，需要清空集群数据后重跑 init hook 重建集群。
- 密码通过容器参数注入 `requirepass` / `masterauth`，配置写在 ConfigMap，不落在数据卷上。

## MySQL 主从复制说明

安装/升级完成后，Helm 运行一个 hook Job：

1. 等待主库、从库都可连接；
2. 在主库创建（或确认）复制账号 `slave@%`；
3. 若从库已在复制，直接退出；
4. 否则 `FLUSH TABLES WITH READ LOCK` → 取 `SHOW MASTER STATUS` 位点 → `UNLOCK TABLES`；
5. 在从库执行 `CHANGE MASTER TO` + `START SLAVE`，轮询 `SHOW SLAVE STATUS` 直到两个 `Running: Yes`。

查看结果：

```bash
kubectl -n nextcloud logs job/nextcloud-mysql-replication
kubectl -n nextcloud exec -it nextcloud-mysql-master-0 -- \
  mysql -uroot -p -e "SHOW MASTER STATUS\G"
kubectl -n nextcloud exec -it nextcloud-mysql-slave-0 -- \
  mysql -uroot -p -e "SHOW SLAVE STATUS\G"
```

Job 失败（`backoffLimit` 用完）时 `helm install` 会整体失败，用
`kubectl -n nextcloud logs job/nextcloud-mysql-replication` 定位；修复后
`helm upgrade` 重跑即可（脚本幂等）。

## 升级 / 回滚 / 卸载

```bash
helm upgrade nextcloud ./nextcloud-helm -n nextcloud
helm rollback nextcloud 1 -n nextcloud
helm uninstall nextcloud -n nextcloud
```

- StatefulSet（MySQL 主从、Redis Cluster）设置了 `persistentVolumeClaimRetentionPolicy.whenDeleted: Delete`，在支持该特性的集群上，卸载时其 PVC 会一并删除；
- Nextcloud 数据 PVC 是 release 管理的独立 PVC，`helm uninstall` 也会删除；
- 需要保留数据时请在卸载前自行备份，或使用 `existingClaim` 复用自己管理的 PVC。

## 故障排查

| 现象 | 排查 |
| --- | --- |
| Pod `Pending`，PVC 无法绑定 | `kubectl describe pvc`；确认 StorageClass 存在（如 `csi-cephfs-sc` / `managed-nfs-storage` / `nfs-client`）、CSI 或 NFS 后端可用 |
| MySQL init 容器报权限错误 | 数据目录属主需为 `999:999`，initContainer 会 `chown`；若 NFS 不允许 chown，改用 `securityContext.fsGroup` 或预置目录 |
| Nextcloud 首次启动很慢 / 一直未就绪 | 首次要 rsync 整个 `/usr/src/nextcloud` 到 PVC，CephFS/NFS 上可能 15 分钟以上；默认探针关闭，等 `status.php` 返回 `installed:true` 即可；存储性能正常后可 `--set nextcloud.probes.enabled=true`（startupProbe 最多 15 分钟） |
| Nextcloud 安装失败（data 目录不可写 / 0 字节 config.php） | Deployment 已有 `fix-pvc-permissions` initContainer 处理：chown `html/data/config`，并在 `config.php` 为空时删除 `config.php` 与 `version.php` 以触发重新初始化；也可进 Pod 以 www-data 手动执行 `occ maintenance:install` |
| cluster-config Job 失败 | 看日志 `kubectl -n nextcloud logs job/nextcloud-cluster-config`；镜像缺少 onlyoffice 应用只会告警；Nextcloud 31 需嵌套 `redis.cluster` 配置 |
| OnlyOffice 连接器未配置 | Nextcloud 官方镜像不含 onlyoffice 应用：cluster-config Job 会尝试自动安装；若失败可在应用商店手动安装后执行 `helm upgrade` 重跑 Job |
| hook Job 失败 | `kubectl -n nextcloud logs job/<name>`；`mysql.replication.enabled=false` 可临时跳过主从配置 |
| `helm test` 失败 | `kubectl -n nextcloud logs nextcloud-test-connection`，确认 Service/Pod 就绪且 cluster-config Job 已把 Service FQDN 写入 trusted_domains |
| 集群重启/Pod 重建后 Redis `cluster_state:fail` | Redis 6.2 按 Pod IP 建集群，Pod IP 变化后节点表失效；使用默认 Redis 7 + `useHostnameAddresses=true` 按 Pod 主机名寻址可自动恢复。旧 6.2 集群需清空各节点：`redis-cli -a <pass> flushall; redis-cli -a <pass> cluster reset hard`，升级到 Redis 7 后重跑 hook；重置只清缓存，不影响 Nextcloud 文件 |

## 本地验证

```bash
helm lint ./nextcloud-helm
helm template nextcloud ./nextcloud-helm -n nextcloud > /tmp/nextcloud.yaml
```

覆盖过的渲染场景：

* 默认 values
* `mysql.replication.enabled=false`
* `nextcloud.ingress.enabled=true` + TLS
* `nextcloud.service.type=ClusterIP`（不输出 `nodePort`）
* release 名不是 `nextcloud`（资源名带前缀）
* 全部 `existingClaim` + `nfsProvisioner.enabled=false`
* `redis.enabled=false` + `mysql.slave.persistence.enabled=false`
* `onlyoffice.enabled=false`

## 完整清理步骤

以下步骤以 release `nextcloud`、namespace `nextcloud` 为例，会删除所有数据和 Helm 资源。
**如需保留数据请先备份**。

```bash
export KUBECONFIG=/root/.kube/config-direct

# 1. 卸载 release（删除 Deployment/StatefulSet/Service/PVC 等 release 管理的资源）
helm uninstall nextcloud -n nextcloud

# 2. 删除整个命名空间（会一并清理 hook Job、PVC 等残留资源）
kubectl delete namespace nextcloud --wait=true

# 3. 确认资源已清空
kubectl get ns | grep nextcloud
kubectl get pod,pvc,pv,job -A | grep nextcloud || echo "clean"

# 4. 若集群不支持 StatefulSet 的 PVC 自动回收，手动删除遗留 PVC
kubectl get pvc -A | grep nextcloud | awk '{print $1,$2}' | xargs -r -n2 sh -c 'kubectl -n "$0" delete pvc "$1"'
```

### 清理 CephFS 数据

删除 PVC 后 CephFS CSI 会异步删除子卷，MDS 需要时间回收空间（可能几分钟到十几分钟）：

```bash
# 登录 Ceph 节点后
ceph fs subvolume ls cephfs csi          # 查看 csi 组剩余子卷
ceph df                                  # 查看 cephfs_data / cephfs_metadata 池
ceph -s | grep -i health

# 若测试子卷未自动删除，可按名称删除（group 为位置参数）
# ceph fs subvolume rm cephfs <subvol-name> csi --force
```

> 本 chart 创建的 PVC 对应的子卷会在 PVC 删除后被 CSI 回收；不要删除其他命名空间已有 PVC 的子卷。
> 若删除 namespace 后 PVC 仍处于 Terminating，多为 CSI 子卷删除慢，可等待后重试。

### 清理 NFS 数据（仅在使用 NFS SC 时）

- 使用本 chart 自建的 `nfs-client` SC 时，`reclaimPolicy: Delete` 且 `archiveOnDelete: "false"`，删除 PVC 会直接删除目录，不会产生 `archived-pvc-*`；
- 如使用旧的 `managed-nfs-storage` SC，先确认其 `parameters.archiveOnDelete`，否则 NFS 上会残留 `archived-pvc-<uuid>` 目录，需要在 NFS 服务端手工删除。

### 清理 Chart 自建的集群级资源

默认 `nfsProvisioner.enabled=false`，不会创建集群级资源；若曾开启，`helm uninstall` 会按 Helm 管理删除
`StorageClass`（`nfs-client`）、`ClusterRole` 和 `ClusterRoleBinding`，可用以下命令确认：

```bash
kubectl get sc | grep nfs-client
kubectl get clusterrole,clusterrolebinding | grep -i nfs
```

### 清理本地临时文件

```bash
rm -f /root/nextcloud-install.log /root/nextcloud-values-*.yaml
```

## helm install 输出

```
NAME: nextcloud
LAST DEPLOYED: Tue Dec 15 12:05:07 2026
NAMESPACE: nextcloud
STATUS: deployed
REVISION: 1
NOTES:
==============================================================
 Nextcloud 已部署到命名空间 nextcloud（release: nextcloud）
==============================================================

1) 访问入口
   http://<任意节点IP>:32058
   Nextcloud 会自动执行安装（occ maintenance:install），管理员账号：
     用户名 : admin
     密码   : CHANGE_ME_ADMIN_PASSWORD
   trusted_domains: nextcloud.example.com, localhost

   Redis Cluster（由 cluster-config hook Job 在安装完成后自动写入，也可手动执行 occ 配置）：
     节点数 : 6（1 从/主）
     服务   : nextcloud-redis:6379
     密码   : CHANGE_ME_REDIS_PASSWORD
   OnlyOffice : 浏览器直连端口 32059（需在 Nextcloud 应用商店安装 onlyoffice 应用）

   OnlyOffice 安装后配置（Nextcloud 管理设置 → ONLYOFFICE）：
     1. 在 Nextcloud 应用商店安装并启用 OnlyOffice 连接器应用
     2. 填写以下信息：
        ONLYOFFICE Docs 地址（浏览器访问）:
          http://<任意节点IP>:32059
        服务器内部请求 ONLYOFFICE Docs 的地址:
          http://nextcloud-onlyoffice.nextcloud.svc.cluster.local:80
        ONLYOFFICE Docs 内部请求服务器的地址:
          http://nextcloud.nextcloud.svc.cluster.local:80
        密钥（JWT）:
          kubectl -n nextcloud get cm nextcloud-onlyoffice-config -o jsonpath='{.data.jwt-secret}'
        授权标头:
          Authorization
     3. 若 ONLYOFFICE Docs 使用 https 自签证书，勾选“关闭证书校验（不安全）”
     4. 保存后点击连接测试；编辑由浏览器直接访问 ONLYOFFICE Docs 地址
     说明：ONLYOFFICE Docs 地址必须是浏览器可达的地址；两个“内部…”地址供集群内互访

2) 组件状态
   - MySQL Master    : nextcloud-mysql-master（StatefulSet）
   - MySQL Slave     : nextcloud-mysql-slave（复制由 Helm hook Job 自动建立）
   - Redis           : nextcloud-redis
   - Nextcloud       : nextcloud

   查看：
     kubectl -n nextcloud get pods,pvc,svc
     kubectl -n nextcloud logs nextcloud-mysql-replication --tail=50

3) 校验
     helm test nextcloud -n nextcloud
     kubectl -n nextcloud exec -it nextcloud-mysql-master-0 -c mysql -- mysql -uroot -p -e "SHOW MASTER STATUS; SHOW SLAVE STATUS\G"

4) 注意
   - 数据库口令统一放在 nextcloud-mysql。
   - 卸载：helm uninstall nextcloud -n nextcloud
     会删除各组件 PVC（StatefulSet 设置 whenDeleted: Delete）；需要保留数据请先备份。
```
