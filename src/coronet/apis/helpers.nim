## Shared helpers for the HTTP API modules.
##
## Ports the generic request-event helpers from PocketBase
## `core/event_request.go`, `apis/record_helpers.go` and
## `apis/middlewares_rate_limit.go`.

import std/[json, strutils, net, options, tables]
import ../core/[types, request, collections_db]

export types

# ---------------------------------------------------------------------------
# Event inheritance

proc inherit*[T: RequestEvent](e: RequestEvent, ev: T): T =
  ## Copies the base request-event fields into a derived event.
  result = ev
  result.app = e.app
  result.request = e.request
  result.response = e.response
  result.auth = e.auth
  result.bodyData = e.bodyData
  result.bodyFiles = e.bodyFiles
  result.store = e.store
  result.parsedBodyFlag = e.parsedBodyFlag

# ---------------------------------------------------------------------------
# Collection context

proc requireCollection*(e: RequestEvent, param = "collection"): Collection =
  ## Resolves the collection from the path parameter or raises PB's 404.
  if e.isNil or e.app.isNil or e.request.isNil:
    raise notFoundError("Missing collection context.")
  let collection = findCollection(e.app, e.pathParam(param))
  if collection.isNil:
    raise notFoundError("Missing collection context.")
  collection

# ---------------------------------------------------------------------------
# IP helpers

proc parseIpOpt(s: string): Option[IpAddress] =
  let value = s.strip
  if value.len == 0:
    return none(IpAddress)
  try:
    some(parseIpAddress(value))
  except ValueError:
    none(IpAddress)

proc ipBytes(ip: IpAddress): seq[uint8] =
  case ip.family
  of IpAddressFamily.IPv4:
    result = @[ip.address_v4[0], ip.address_v4[1],
               ip.address_v4[2], ip.address_v4[3]]
  of IpAddressFamily.IPv6:
    result = newSeq[uint8](16)
    for i in 0 ..< 16:
      result[i] = ip.address_v6[i]

proc formatIpExpanded(ip: IpAddress): string =
  ## Mirrors Go's `netip.Addr.StringExpanded()` (IPv6 uses full groups).
  const hexDigits = "0123456789abcdef"
  case ip.family
  of IpAddressFamily.IPv4:
    result = $ip
  of IpAddressFamily.IPv6:
    result = ""
    for g in 0 ..< 8:
      if g > 0:
        result.add ':'
      let v = (uint16(ip.address_v6[g * 2]) shl 8) or
              uint16(ip.address_v6[g * 2 + 1])
      result.add hexDigits[(v shr 12) and 0xF]
      result.add hexDigits[(v shr 8) and 0xF]
      result.add hexDigits[(v shr 4) and 0xF]
      result.add hexDigits[v and 0xF]

proc headerValues(e: RequestEvent, name: string): seq[string] =
  if e.isNil or e.request.isNil or e.request.headers.isNil:
    return @[]
  let key = e.request.headers.toCaseInsensitive(name)
  if not e.request.headers.table.hasKey(key):
    return @[]
  e.request.headers.table[key]

proc stripIpPort(s: string): string =
  var v = s.strip
  if v.len == 0:
    return ""
  if v[0] == '[':
    let idx = v.find(']')
    if idx > 0:
      return v[1 ..< idx]
  let colon = v.rfind(':')
  if colon > 0 and v.find(':') == colon:
    let portPart = v[colon + 1 .. ^1]
    if portPart.len > 0 and portPart.allCharsInSet({'0'..'9'}):
      return v[0 ..< colon]
  v

proc expandedOrRaw(ipStr: string): string =
  let p = parseIpOpt(ipStr)
  if p.isSome:
    return formatIpExpanded(p.get)
  if ipStr.len == 0:
    return "invalid IP"
  ipStr

proc remoteIp*(e: RequestEvent): string =
  ## Direct socket peer IP (normalized like PocketBase's Event.RemoteIP).
  if e.isNil or e.request.isNil:
    return "invalid IP"
  let raw = if e.request.remoteIp.len > 0: e.request.remoteIp
            elif e.request.realIp.len > 0: e.request.realIp
            else: ""
  expandedOrRaw(stripIpPort(raw))

proc realIp*(e: RequestEvent): string =
  ## Returns the real client IP honoring settings.trustedProxy.headers and
  ## settings.trustedProxy.useLeftmostIP, falling back to the socket peer IP.
  if e.isNil or e.request.isNil:
    return "invalid IP"

  var trustedHeaders: seq[string]
  var useLeftmost = false
  if not e.app.isNil and not e.app.settings.isNil and
     e.app.settings.kind == JObject:
    let tp = e.app.settings.getOrDefault("trustedProxy")
    if not tp.isNil and tp.kind == JObject:
      let hs = tp.getOrDefault("headers")
      if not hs.isNil and hs.kind == JArray:
        for item in hs:
          if not item.isNil and item.kind == JString:
            trustedHeaders.add item.str
      let left = tp.getOrDefault("useLeftmostIP")
      if not left.isNil and left.kind == JBool:
        useLeftmost = left.bval

  for h in trustedHeaders:
    let vals = headerValues(e, h)
    if vals.len == 0:
      continue
    # The HTTP parser already split the header line on commas (and repeated
    # lines are appended), so rebuild the whole IP list from every piece.
    # (Go reads only the last line; repeated proxy header lines are rare.)
    let raw = vals.join(",")
    if raw.strip.len == 0:
      continue
    let ips = raw.split(',')
    if useLeftmost:
      for item in ips:
        let parsed = parseIpOpt(item)
        if parsed.isSome:
          return formatIpExpanded(parsed.get)
    else:
      for i in countdown(ips.len - 1, 0):
        let parsed = parseIpOpt(ips[i])
        if parsed.isSome:
          return formatIpExpanded(parsed.get)

  # Fallback to the peer IP. Prefer the already processed request.realIp when
  # present (newRequest initialises it to remoteIp).
  let fallback = if e.request.realIp.len > 0: e.request.realIp
                 else: e.request.remoteIp
  expandedOrRaw(stripIpPort(fallback))

proc ipInPrefix(ip, netIp: IpAddress, bits: int): bool =
  if ip.family != netIp.family:
    return false
  let a = ipBytes(ip)
  let b = ipBytes(netIp)
  var remaining = bits
  for i in 0 ..< a.len:
    if remaining <= 0:
      break
    let take = min(8, remaining)
    let mask =
      if take == 8: 0xFF'u8
      else: uint8(((1 shl take) - 1) shl (8 - take))
    if (a[i] and mask) != (b[i] and mask):
      return false
    remaining -= take
  true

proc matchesIpOrSubnet(item: string, ip: IpAddress): bool =
  let slash = item.find('/')
  if slash >= 0:
    if item.find('/', slash + 1) >= 0:
      return false
    let addrPart = item[0 ..< slash].strip
    let bitsPart = item[slash + 1 .. ^1].strip
    if bitsPart.len == 0 or not bitsPart.allCharsInSet({'0'..'9'}):
      return false
    let bits =
      try: parseInt(bitsPart)
      except ValueError: return false
    let netIpOpt = parseIpOpt(addrPart)
    if netIpOpt.isNone:
      return false
    let netIp = netIpOpt.get
    let maxBits =
      if netIp.family == IpAddressFamily.IPv4: 32 else: 128
    if bits < 0 or bits > maxBits:
      return false
    return ipInPrefix(ip, netIp, bits)
  else:
    let ipAddrOpt = parseIpOpt(item)
    if ipAddrOpt.isNone:
      return false
    let ipAddr = ipAddrOpt.get
    ip.family == ipAddr.family and ipBytes(ip) == ipBytes(ipAddr)

proc isIPInList*(ipsOrSubnets: openArray[string], ip: string): bool =
  ## Checks whether `ip` matches any individual IP or CIDR subnet in the list.
  if ipsOrSubnets.len == 0 or ip.len == 0:
    return false
  let searchOpt = parseIpOpt(ip)
  if searchOpt.isNone:
    return false
  let searchAddr = searchOpt.get
  for item in ipsOrSubnets:
    if matchesIpOrSubnet(item, searchAddr):
      return true
  false
