#!/system/bin/sh
#
# subconv.sh - 把订阅转换成 sing-box 配置
#
# 用法: subconv.sh <订阅文件> <sing-box 配置> [yq] [sing-box]
#
# 支持四种输入:
#   1. sing-box 配置(含 outbounds) -> 只取其中的节点, 其余保留原配置
#   2. mihomo/Clash 订阅(含 proxies) -> 只转换 proxies, 其余保留原配置
#   3. 分享链接列表(vless/trojan/hysteria2/ss, 可 base64) -> 转成节点后合并
#   4. 其它 -> 报错, 原配置不动
#
# 任何失败都不会破坏原配置: 只有 sing-box check 通过后才会落盘.

tmp_dir=""
cleanup() {
  [ -n "${tmp_dir}" ] && [ -d "${tmp_dir}" ] && rm -rf "${tmp_dir}"
}

die() {
  echo "[subconv] 错误: $*" >&2
  cleanup
  exit 1
}

src_file="${1}"
dst_config="${2}"

[ -f "${src_file}" ] || die "订阅文件不存在: ${src_file}"
[ -f "${dst_config}" ] || die "sing-box 配置不存在: ${dst_config}"

yq_bin="${3}"
singbox_bin="${4}"
if [ -z "${yq_bin}" ]; then
  if command -v yq >/dev/null 2>&1; then
    yq_bin="yq"
  else
    _box_root="${box_dir}"
    if [ -z "${_box_root}" ] && [ -n "${bin_path}" ]; then
      _box_root="$(cd "$(dirname "${bin_path}")/.." 2>/dev/null && pwd)"
    fi
    yq_bin="${_box_root}/bin/yq"
  fi
fi
if [ -z "${singbox_bin}" ]; then
  if [ -n "${bin_path}" ] && [ -x "${bin_path}" ]; then
    singbox_bin="${bin_path}"
  else
    singbox_bin="sing-box"
  fi
fi

if ! "${yq_bin}" --version >/dev/null 2>&1; then
  die "找不到 yq: ${yq_bin} (可执行 box.tool upyq 下载)"
fi

tmp_dir="$(mktemp -d)" || die "无法创建临时目录"
trap cleanup EXIT INT TERM

cat > "${tmp_dir}/links.awk" <<'AWKEOF'
function hexv(h,   i, c, v) {
  h = tolower(h)
  v = 0
  for (i = 1; i <= length(h); i++) {
    c = index("0123456789abcdef", substr(h, i, 1)) - 1
    if (c < 0) return -1
    v = v * 16 + c
  }
  return v
}

function urldec(s,   out, i, c, d) {
  if (s == "") return ""
  out = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (c == "%" && i + 2 <= length(s)) {
      d = hexv(substr(s, i + 1, 2))
      if (d >= 0) {
        out = out sprintf("%c", d)
        i += 2
        continue
      }
    }
    if (c == "+") out = out " "
    else out = out c
  }
  return out
}

function jstr(s,   out, i, c) {
  out = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (c == "\"") out = out "\\\""
    else if (c == "\\") out = out "\\\\"
    else if (c == "\n") out = out "\\n"
    else if (c == "\r") out = out "\\r"
    else if (c == "\t") out = out "\\t"
    else out = out c
  }
  return "\"" out "\""
}

function qget(q, k,   n, a, i, p) {
  if (q == "") return ""
  n = split(q, a, "&")
  for (i = 1; i <= n; i++) {
    p = index(a[i], "=")
    if (p > 1 && substr(a[i], 1, p - 1) == k) return substr(a[i], p + 1)
  }
  return ""
}

function split_hostport(hp,   arr, p, rest, i) {
  if (substr(hp, 1, 1) == "[") {
    p = index(hp, "]")
    if (p == 0) return 0
    arr["host"] = substr(hp, 2, p - 2)
    rest = substr(hp, p + 1)
    if (substr(rest, 1, 1) != ":") return 0
    arr["port"] = substr(rest, 2)
  } else {
    p = 0
    rest = hp
    while ((i = index(rest, ":")) > 0) { p = p + i; rest = substr(rest, i + 1) }
    if (p == 0) return 0
    arr["host"] = substr(hp, 1, p - 1)
    arr["port"] = substr(hp, p + 1)
  }
  if (arr["host"] == "" || arr["port"] == "") return 0
  return 1
}

function tls_block(sni, fp, pbk, sid, alpn) {
  s = "{\"enabled\":true"
  if (sni != "") s = s ",\"server_name\":" jstr(sni)
  if (alpn != "") s = s ",\"alpn\":[\"" alpn "\"]"
  if (pbk != "") {
    s = s ",\"reality\":{\"enabled\":true,\"public_key\":" jstr(pbk)
    if (sid != "") s = s ",\"short_id\":" jstr(sid)
    s = s "}"
    if (fp == "") fp = "chrome"
  }
  if (fp != "") s = s ",\"utls\":{\"enabled\":true,\"fingerprint\":" jstr(fp) "}"
  return s "}"
}

function emit(s) {
  if (s == "") return
  if (cnt > 0) printf ","
  printf "%s", s
  cnt++
}

BEGIN { cnt = 0; skipped = 0; printf "[" }

{
  line = $0
  sub(/\r$/, "", line)
  sub(/^[ \t]+/, "", line)
  sub(/[ \t]+$/, "", line)
  if (line == "") next
  if (index(line, "://") == 0) next

  scheme = tolower(substr(line, 1, index(line, "://") - 1))
  if (scheme == "vmess") { skipped++; next }
  if (scheme != "vless" && scheme != "trojan" && scheme != "hysteria2" && scheme != "hy2" && scheme != "ss") next

  rest = substr(line, index(line, "://") + 3)
  hpos = index(rest, "#")
  if (hpos > 0) {
    name = urldec(substr(rest, hpos + 1))
    rest = substr(rest, 1, hpos - 1)
  } else name = ""

  qpos = index(rest, "?")
  if (qpos > 0) {
    query = substr(rest, qpos + 1)
    body = substr(rest, 1, qpos - 1)
  } else { query = ""; body = rest }

  if (scheme == "vless" || scheme == "trojan") {
    apos = index(body, "@")
    if (apos == 0) next
    userinfo = substr(body, 1, apos - 1)
    hp = substr(body, apos + 1)
    delete hp_arr
    if (!split_hostport(hp, hp_arr)) next
    uuid = urldec(userinfo)
    if (uuid == "") next
    sni = urldec(qget(query, "sni"))
    if (sni == "") sni = urldec(qget(query, "servername"))
    if (sni == "") sni = urldec(qget(query, "peer"))
    pbk = urldec(qget(query, "pbk"))
    sid = urldec(qget(query, "sid"))
    fp = urldec(qget(query, "fp"))
    alpn = urldec(qget(query, "alpn"))
    flow = urldec(qget(query, "flow"))
    sec = tolower(urldec(qget(query, "security")))
    net = tolower(urldec(qget(query, "type")))
    path = urldec(qget(query, "path"))
    host = urldec(qget(query, "host"))
    svc = urldec(qget(query, "serviceName"))

    tls_on = (scheme == "trojan" || sec == "tls" || sec == "reality" || pbk != "" || (sni != "" && sec != "none"))
    obj = "{\"type\":" jstr(scheme) ",\"tag\":" jstr(name == "" ? hp_arr["host"] ":" hp_arr["port"] : name)
    obj = obj ",\"server\":" jstr(hp_arr["host"]) ",\"server_port\":" hp_arr["port"]
    if (scheme == "vless") {
      obj = obj ",\"uuid\":" jstr(uuid) ",\"packet_encoding\":\"xudp\""
      if (flow != "") obj = obj ",\"flow\":" jstr(flow)
    } else {
      obj = obj ",\"password\":" jstr(uuid)
    }
    if (tls_on) obj = obj ",\"tls\":" tls_block(sni, fp, pbk, sid, alpn)
    if (net == "ws") {
      obj = obj ",\"transport\":{\"type\":\"ws\",\"path\":" jstr(path == "" ? "/" : path)
      if (host != "") obj = obj ",\"headers\":{\"Host\":" jstr(host) "}"
      obj = obj "}"
    } else if (net == "grpc") {
      obj = obj ",\"transport\":{\"type\":\"grpc\",\"service_name\":" jstr(svc) "}"
    } else if (net == "http" || net == "h2") {
      obj = obj ",\"transport\":{\"type\":\"http\",\"path\":" jstr(path == "" ? "/" : path)
      if (host != "") obj = obj ",\"host\":[\"" host "\"]"
      obj = obj "}"
    }
    obj = obj "}"
    emit(obj)
    next
  }

  if (scheme == "hysteria2" || scheme == "hy2") {
    apos = index(body, "@")
    if (apos == 0) next
    pass = urldec(substr(body, 1, apos - 1))
    hp = substr(body, apos + 1)
    delete hp_arr
    if (!split_hostport(hp, hp_arr)) next
    sni = urldec(qget(query, "sni"))
    if (sni == "") sni = urldec(qget(query, "peer"))
    obfs = urldec(qget(query, "obfs"))
    obfspw = urldec(qget(query, "obfs-password"))
    if (obfspw == "") obfspw = urldec(qget(query, "obfs_password"))
    obj = "{\"type\":\"hysteria2\",\"tag\":" jstr(name == "" ? hp_arr["host"] ":" hp_arr["port"] : name)
    obj = obj ",\"server\":" jstr(hp_arr["host"]) ",\"server_port\":" hp_arr["port"]
    obj = obj ",\"password\":" jstr(pass)
    if (obfs != "") obj = obj ",\"obfs\":{\"type\":" jstr(obfs) ",\"password\":" jstr(obfspw) "}"
    obj = obj ",\"tls\":" tls_block(sni, "", "", "", "") "}"
    emit(obj)
    next
  }

  if (scheme == "ss") {
    plugin = urldec(qget(query, "plugin"))
    apos = index(body, "@")
    if (apos == 0) next
    userinfo = substr(body, 1, apos - 1)
    hp = substr(body, apos + 1)
    delete hp_arr
    if (!split_hostport(hp, hp_arr)) next
    if (index(userinfo, ":") == 0) {
      while (length(userinfo) % 4 != 0) userinfo = userinfo "="
      cmd = "printf %s " jstr(userinfo) " | base64 -d 2>/dev/null"
      dec = ""
      cmd | getline dec
      close(cmd)
      if (dec != "") userinfo = dec
    }
    p = index(userinfo, ":")
    if (p == 0) next
    method = substr(userinfo, 1, p - 1)
    passwd = substr(userinfo, p + 1)
    obj = "{\"type\":\"shadowsocks\",\"tag\":" jstr(name == "" ? hp_arr["host"] ":" hp_arr["port"] : name)
    obj = obj ",\"server\":" jstr(hp_arr["host"]) ",\"server_port\":" hp_arr["port"]
    obj = obj ",\"method\":" jstr(method) ",\"password\":" jstr(passwd)
    if (plugin != "") {
      if (index(plugin, "obfs") == 1) {
        mode = "http"
        phost = ""
        n = split(plugin, pa, ";")
        for (i = 2; i <= n; i++) {
          if (substr(pa[i], 1, 5) == "obfs=") mode = substr(pa[i], 6)
          else if (substr(pa[i], 1, 10) == "obfs-host=") phost = substr(pa[i], 11)
        }
        obj = obj ",\"plugin\":\"obfs-local\",\"plugin_opts\":" jstr("obfs=" mode ";obfs-host=" phost)
      }
    }
    obj = obj "}"
    emit(obj)
    next
  }

  next
}

END {
  printf "]"
  if (skipped > 0) printf "[subconv] 跳过 %d 个 vmess:// 节点(暂不支持)\n", skipped > "/dev/stderr"
}
AWKEOF

map_expr='
.proxies
| map(with_entries(.key |= (sub("-"; "_") | sub("-"; "_"))))
| map(
    . as $p
    | ($p.type | downcase) as $t0
    | (if $t0 == "socks5" then "socks" elif $t0 == "ss" then "shadowsocks" elif $t0 == "hy2" then "hysteria2" else $t0 end) as $t
    | {"type": $t,
       "tag": (if (($p.name // "") | tostring) == "" then (($p.server | tostring) + ":" + ($p.port | tostring)) else ($p.name | tostring) end),
       "server": ($p.server | tostring),
       "server_port": ($p.port | tonumber)}
      + (if $t == "vless" then
           {"uuid": $p.uuid, "packet_encoding": "xudp"}
           + (if ($p.flow // "") != "" then {"flow": $p.flow} else {} end)
         elif $t == "vmess" then
           {"uuid": $p.uuid, "security": ($p.cipher // "auto"), "alter_id": (($p.alter_id // 0) | tonumber), "packet_encoding": "xudp"}
         elif $t == "shadowsocks" then
           {"method": ($p.cipher // "aes-128-gcm"), "password": ($p.password // "")}
           + (if ($p.plugin // "") == "obfs" then
                {"plugin": "obfs-local", "plugin_opts": ("obfs=" + ($p.plugin_opts.mode // "http") + ";obfs-host=" + ($p.plugin_opts.host // ""))}
              elif ($p.plugin // "") == "v2ray-plugin" then
                {"plugin": "v2ray-plugin", "plugin_opts": ((if ($p.plugin_opts.tls // false) then "tls;" else "" end) + "mode=websocket")}
              else {} end)
         elif $t == "trojan" then
           {"password": ($p.password // "")}
         elif $t == "hysteria2" then
           {"password": ($p.password // "")}
           + (if ($p.obfs // "") != "" then {"obfs": {"type": $p.obfs, "password": ($p.obfs_password // "")}} else {} end)
           + (if ($p.up // null) != null then {"up_mbps": ($p.up | tonumber)} else {} end)
           + (if ($p.down // null) != null then {"down_mbps": ($p.down | tonumber)} else {} end)
         elif $t == "tuic" then
           {"uuid": $p.uuid, "password": ($p.password // ""), "congestion_control": ($p.congestion_controller // "bbr"), "udp_relay_mode": ($p.udp_relay_mode // "native")}
         elif $t == "socks" then
           {"version": "5"}
           + (if ($p.username // "") != "" then {"username": $p.username} else {} end)
           + (if ($p.password // "") != "" then {"password": $p.password} else {} end)
         elif $t == "http" then
           (if ($p.username // "") != "" then {"username": $p.username} else {} end)
           + (if ($p.password // "") != "" then {"password": $p.password} else {} end)
         else {} end)
      + (if ($t == "socks") or ($t == "http") then {} else
           (if (($p.tls // false) == true) or (($p.reality_opts // null) != null) or ($t == "trojan") or ($t == "hysteria2") or ($t == "tuic") then
              {"tls":
                ({"enabled": true}
                + (if (($p.servername // $p.sni // "") | tostring) != "" then {"server_name": ($p.servername // $p.sni)} else {} end)
                + (if ($p.alpn // null) != null then {"alpn": $p.alpn} else {} end)
                + (if ($p.skip_cert_verify // false) == true then {"insecure": true} else {} end)
                + (if ($p.reality_opts // null) != null then
                     {"reality": {"enabled": true, "public_key": ($p.reality_opts."public-key" // ""), "short_id": ($p.reality_opts."short-id" // "")},
                      "utls": {"enabled": true, "fingerprint": ($p.client_fingerprint // "chrome")}}
                   elif ($p.client_fingerprint // "") != "" then
                     {"utls": {"enabled": true, "fingerprint": $p.client_fingerprint}}
                   else {} end))}
            else {} end)
         end)
      + (if ($t == "vless") or ($t == "vmess") or ($t == "trojan") then
           (if ($p.network // "tcp") == "ws" then
              {"transport": {"type": "ws", "path": ($p.ws_opts.path // "/"), "headers": ($p.ws_opts.headers // {})}}
            elif ($p.network // "tcp") == "grpc" then
              {"transport": {"type": "grpc", "service_name": ($p.grpc_opts."grpc-service-name" // "")}}
            elif (($p.network // "tcp") == "http") or (($p.network // "tcp") == "h2") then
              {"transport": {"type": "http", "path": ($p.http_opts.path // "/")}}
            else {} end)
         else {} end)
  )
| map(select(.type == "vless" or .type == "vmess" or .type == "shadowsocks" or .type == "trojan" or .type == "hysteria2" or .type == "tuic" or .type == "socks" or .type == "http"))
| unique_by(.tag)
'

out_nodes_expr='
(.outbounds // [])
| map(select(.type != "selector" and .type != "urltest" and .type != "direct" and .type != "block" and .type != "dns" and .type != "load-balance"))
| map(select((.type // "") != ""))
| map(if (((.tag // "") | tostring) == "") then (. + {"tag": (((.server // "") | tostring) + ":" + ((.server_port // .port // 0) | tostring))}) else . end)
| unique_by(.tag)
'

apply_expr='
(load("nodes.json")) as $nodes
| (.outbounds | map(select(.tag == "direct"))) as $direct
| .outbounds = (
    [{"type": "selector", "tag": "proxy", "outbounds": (["自动选择"] + ($nodes | map(.tag))), "default": "自动选择"}]
    + [{"type": "urltest", "tag": "自动选择", "outbounds": ($nodes | map(.tag)), "url": "https://www.gstatic.com/generate_204", "interval": "5m", "tolerance": 50}]
    + $nodes
    + $direct
  )
| .route = ((.route // {}) | .final = "proxy")
| .dns = ((.dns // {}) | .servers = ((.servers // []) | map(if .tag == "remote" then .detour = "proxy" else . end)))
'

# 判断是否是分享链接列表(明文或 base64), 命中则把解码结果写进 links.txt
decode_links() {
  _out="$1"
  if busybox grep -qE '^(vless|vmess|trojan|ss|hysteria2|hy2)://' "${src_file}" 2>/dev/null \
     || grep -qE '^(vless|vmess|trojan|ss|hysteria2|hy2)://' "${src_file}" 2>/dev/null; then
    cat "${src_file}" > "${_out}"
    return 0
  fi
  for _dec in "base64 -d" "busybox base64 -d"; do
    if ${_dec} "${src_file}" 2>/dev/null > "${tmp_dir}/links.dec"; then
      if grep -qE '^(vless|vmess|trojan|ss|hysteria2|hy2)://' "${tmp_dir}/links.dec" 2>/dev/null; then
        mv -f "${tmp_dir}/links.dec" "${_out}"
        return 0
      fi
    fi
  done
  return 1
}

candidate=""
nodes_json=""

has_outbounds="$("${yq_bin}" 'has("outbounds")' "${src_file}" 2>/dev/null)"
if [ "${has_outbounds}" = "true" ]; then
  echo "[subconv] 检测到 sing-box 配置, 提取其中的节点"
  "${yq_bin}" -o=json "${out_nodes_expr}" "${src_file}" > "${tmp_dir}/nodes.json" 2>"${tmp_dir}/map.err" \
    || die "解析配置失败: $(cat "${tmp_dir}/map.err")"
  nodes_json="${tmp_dir}/nodes.json"
fi

if [ -z "${nodes_json}" ]; then
  has_proxies="$("${yq_bin}" 'has("proxies")' "${src_file}" 2>/dev/null)"
  if [ "${has_proxies}" = "true" ]; then
    echo "[subconv] 检测到 mihomo/Clash 订阅, 开始转换"
    "${yq_bin}" -o=json "${map_expr}" "${src_file}" > "${tmp_dir}/nodes.json" 2>"${tmp_dir}/map.err" \
      || die "解析订阅失败: $(cat "${tmp_dir}/map.err")"
    nodes_json="${tmp_dir}/nodes.json"
  elif decode_links "${tmp_dir}/links.txt"; then
    echo "[subconv] 检测到分享链接列表, 开始转换"
    awk -f "${tmp_dir}/links.awk" "${tmp_dir}/links.txt" > "${tmp_dir}/nodes.json" 2>"${tmp_dir}/awk.err" \
      || die "解析链接失败: $(cat "${tmp_dir}/awk.err")"
    [ -s "${tmp_dir}/awk.err" ] && cat "${tmp_dir}/awk.err" >&2
    nodes_json="${tmp_dir}/nodes.json"
  else
    die "无法识别的订阅格式(既不是 sing-box 配置, 也没有 proxies 字段, 也不是分享链接)"
  fi

fi

node_count="$("${yq_bin}" 'length' "${nodes_json}" 2>/dev/null)"
if [ -z "${node_count}" ] || [ "${node_count}" -le 0 ] 2>/dev/null; then
  die "订阅里没有可用的节点(支持 vless/vmess/ss/trojan/hysteria2/tuic/socks/http, 以及 vless/trojan/ss/hysteria2 链接)"
fi
echo "[subconv] 已转换 ${node_count} 个节点"
cp -f "${dst_config}" "${tmp_dir}/config.json" || die "复制原配置失败"
( cd "${tmp_dir}" && "${yq_bin}" -o=json "${apply_expr}" config.json > config.out.json ) \
  >"${tmp_dir}/apply.log" 2>&1 \
  || die "写入 outbounds 失败: $(cat "${tmp_dir}/apply.log")"
[ -s "${tmp_dir}/config.out.json" ] || die "写入 outbounds 失败: 输出为空"
mv -f "${tmp_dir}/config.out.json" "${tmp_dir}/config.json" || die "写入 outbounds 失败"
candidate="${tmp_dir}/config.json"

if "${singbox_bin}" version >/dev/null 2>&1; then
  if ! "${singbox_bin}" check -c "${candidate}" >"${tmp_dir}/check.log" 2>&1; then
    echo "[subconv] sing-box 校验失败, 保留原配置:" >&2
    cat "${tmp_dir}/check.log" >&2
    cleanup
    exit 1
  fi
  echo "[subconv] sing-box 校验通过"
else
  echo "[subconv] 警告: 找不到 sing-box, 跳过校验" >&2
fi

cp -f "${dst_config}" "${dst_config}.bak" 2>/dev/null
cp -f "${candidate}" "${dst_config}" || die "写入 ${dst_config} 失败"
echo "[subconv] 已更新 ${dst_config}(备份 ${dst_config}.bak)"
cleanup
exit 0
