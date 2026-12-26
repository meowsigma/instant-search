.pragma library

var MAX_QUERY_LEN = 512
var MAX_EXTRA_EXCLUDES = 200
var ALLOWED_FILE_MANAGERS = {
  "auto": true,
  "dolphin": true,
  "folio": true,
  "nautilus": true,
  "nemo": true,
  "thunar": true,
  "xdg-open": true
}

function isSafeAbsPath(path) {
  return typeof path === "string"
    && path.length > 0
    && path.charAt(0) === "/"
    && path.indexOf("\0") === -1
}

function parseUserConfig(rawJson) {
  var fallback = { fileManager: "auto", extraExcludes: [] }
  if (!rawJson || !String(rawJson).trim()) return fallback
  var obj
  try {
    obj = JSON.parse(String(rawJson))
  } catch (e) {
    return fallback
  }
  if (!obj || typeof obj !== "object" || Array.isArray(obj)) return fallback

  var fm = typeof obj.fileManager === "string" ? obj.fileManager.trim().toLowerCase() : "auto"
  if (!ALLOWED_FILE_MANAGERS[fm]) fm = "auto"

  var excludes = []
  if (Array.isArray(obj.extraExcludes)) {
    var seen = Object.create(null)
    for (var i = 0; i < obj.extraExcludes.length && excludes.length < MAX_EXTRA_EXCLUDES; i++) {
      var entry = obj.extraExcludes[i]
      if (typeof entry !== "string") continue
      var cleaned = entry.trim()
      if (!cleaned || cleaned.length > 256) continue
      if (/[\x00-\x1f\x7f]/.test(cleaned)) continue
      if (seen[cleaned]) continue
      seen[cleaned] = true
      excludes.push(cleaned)
    }
  }
  return { fileManager: fm, extraExcludes: excludes }
}

function fileUriFromPath(absPath) {
  if (!isSafeAbsPath(absPath)) return ""
  var segments = absPath.split("/")
  var encoded = []
  for (var i = 0; i < segments.length; i++) {
    // Encode URI component plus single quotes so the URI is safe inside GVariant single-quoted arrays.
    encoded.push(encodeURIComponent(segments[i]).replace(/'/g, "%27"))
  }
  return "file://" + encoded.join("/")
}

function stripAnsiAndControls(raw) {
  return String(raw || "")
    // Strip ANSI CSI and OSC terminal escape sequences before removing control bytes.
    .replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, "")
    .replace(/\x1b\][^\x07]*(?:\x07|\x1b\\)/g, "")
    .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]+/g, "")
}

function unwrapPathToken(token) {
  var t = String(token || "").trim()
  if (t.length >= 2) {
    var first = t.charAt(0)
    var last = t.charAt(t.length - 1)
    if ((first === "'" && last === "'") || (first === '"' && last === '"')) {
      t = t.slice(1, -1).trim()
    }
  }
  if (/^file:\/\//i.test(t)) {
    var rest = t.replace(/^file:\/\/(?:localhost)?/i, "")
    try {
      t = decodeURIComponent(rest)
    } catch (e) {
      t = rest
    }
  }
  return t
}

function sanitizePaste(raw) {
  var cleaned = stripAnsiAndControls(raw)
  var trimmed = cleaned.trim()
  if (!trimmed) return ""

  var s
  if (/[\r\n]/.test(trimmed) && trimmed.indexOf("/") !== -1) {
    // Terminal-wrapped paths contain embedded line breaks without spaces;
    // join tightly unless separated by a blank line, trailing whitespace, or a new path root.
    var lines = trimmed.split(/\r\n|\r|\n/)
    var joined = ""
    var prevRaw = ""
    var hadBlank = false
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i]
      var cur = line.replace(/^\s+/, "")
      if (!cur) {
        hadBlank = true
        continue
      }
      if (!joined) {
        joined = cur
      } else if (
        hadBlank
        || /\s$/.test(prevRaw)
        || cur.charAt(0) === "/"
        || cur.indexOf("~/") === 0
        || /^file:\/\//i.test(cur)
      ) {
        joined += " " + cur
      } else {
        joined += cur
      }
      prevRaw = line
      hadBlank = false
    }
    s = joined.replace(/\t+/g, " ")
  } else {
    s = trimmed.replace(/[\r\n\t]+/g, " ")
  }

  s = unwrapPathToken(s).trim()
  if (s.length > MAX_QUERY_LEN) s = s.slice(0, MAX_QUERY_LEN)
  return s
}

function cleanHome(homeDir) {
  return String(homeDir || "").replace(/\/+$/, "")
}

function normalizeTerm(term, homeDir) {
  var t = unwrapPathToken(term)
  var h = cleanHome(homeDir)
  if (h) {
    if (t === "~") t = h
    else if (t.indexOf("~/") === 0) t = h + t.slice(1)
  }
  if (t.indexOf("./") === 0 && t.length > 2) t = t.slice(2)
  while (t.length > 1 && t.charAt(t.length - 1) === "/") t = t.slice(0, -1)
  return t
}

function splitTerms(query, homeDir) {
  var raw = String(query || "").trim()
  if (!raw) return []

  // Keep a single quoted path or file:// URI intact even if it contains spaces.
  var isSingleQuoted = raw.length >= 2 && (
    (raw.charAt(0) === '"' && raw.charAt(raw.length - 1) === '"' && raw.indexOf('"', 1) === raw.length - 1)
    || (raw.charAt(0) === "'" && raw.charAt(raw.length - 1) === "'" && raw.indexOf("'", 1) === raw.length - 1)
  )
  var isFileUri = /^file:\/\//i.test(raw) && !/\s/.test(raw)
  if (isSingleQuoted || isFileUri) {
    var single = normalizeTerm(raw, homeDir)
    return single ? [single] : []
  }

  var parts = raw.split(/\s+/)
  var out = []
  for (var i = 0; i < parts.length; i++) {
    var norm = normalizeTerm(parts[i], homeDir)
    if (norm.length > 0) out.push(norm)
  }
  return out
}

function wantsHidden(terms) {
  for (var i = 0; i < terms.length; i++) {
    var t = terms[i]
    if (t.indexOf("/.") !== -1) return true
    if (t.charAt(0) === "." && t.indexOf("/") !== -1) return true
  }
  return false
}

function resolvePathProbe(rawQuery, terms, homeDir) {
  if (!terms || terms.length !== 1) return null
  var raw = String(rawQuery || "").trim()
  var t = terms[0]
  if (!t) return null

  var anchored = t.charAt(0) === "/"
    || raw === "~"
    || raw.indexOf("~/") === 0
    || raw.indexOf("./") === 0
    || (t.charAt(0) === "." && t.indexOf("/") !== -1)
    || /^["']?file:\/\//i.test(raw)

  if (!anchored && t.indexOf("/") === -1) return null

  var h = cleanHome(homeDir)
  var absPath = t.charAt(0) === "/" ? t : (h ? h + "/" + t : "")
  if (!isSafeAbsPath(absPath)) return null
  return { absPath: absPath, anchored: anchored }
}

function parseProbeOutput(rawText) {
  var lines = String(rawText || "").split("\n")
  var exactLine = ""
  var rootDir = ""
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.indexOf("EXACT:") === 0) exactLine = line.slice(6)
    else if (line.indexOf("ROOT:") === 0) rootDir = line.slice(5)
  }
  return { exactLine: exactLine, rootDir: rootDir }
}

function isInsideDir(path, dir) {
  var d = cleanHome(dir)
  if (!d) return false
  return path === d || path.indexOf(d + "/") === 0
}

function escapePlocatePattern(term) {
  return String(term || "").replace(/[\\*?[\]]/g, "\\$&")
}

function matchesAll(path, lowerTerms) {
  var lower = path.toLowerCase()
  for (var i = 0; i < lowerTerms.length; i++) {
    if (lower.indexOf(lowerTerms[i]) === -1) return false
  }
  return true
}

function splitPath(fullPath) {
  var p = String(fullPath || "")
  var trimmed = p.length > 1 && p.charAt(p.length - 1) === "/" ? p.slice(0, -1) : p
  if (trimmed === "/") return { name: "/", dir: "/" }
  var idx = trimmed.lastIndexOf("/")
  if (idx === -1) return { name: trimmed, dir: "" }
  if (idx === 0) return { name: trimmed.slice(1), dir: "/" }
  return { name: trimmed.slice(idx + 1), dir: trimmed.slice(0, idx) }
}

function shortenHome(dir, homeDir) {
  var d = String(dir || "")
  var h = cleanHome(homeDir)
  if (h && d === h) return "~"
  if (h && d.indexOf(h + "/") === 0) return "~" + d.slice(h.length)
  return d
}

function isHiddenPath(canonicalPath) {
  return String(canonicalPath || "").indexOf("/.") !== -1
}

function parseLines(rawText, lowerTerms, exactLowerQuery, source, homeDir, limit, allowHidden) {
  var lines = String(rawText || "").split("\n")
  var out = []
  var maxItems = limit > 0 ? limit : 100
  var isDirect = source === "direct"

  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line || line.charAt(0) !== "/") continue

    var isDir = line.length > 1 && line.charAt(line.length - 1) === "/"
    var canonical = isDir ? line.slice(0, -1) : line
    if (!isSafeAbsPath(canonical)) continue
    if (!isDirect && !allowHidden && isHiddenPath(canonical)) continue
    if (!isDirect && lowerTerms.length > 0 && !matchesAll(canonical, lowerTerms)) continue

    var parts = splitPath(canonical)
    var nameLower = parts.name.toLowerCase()
    var pathLower = canonical.toLowerCase()
    var score = isDirect ? 120 : 0

    if (exactLowerQuery) {
      if (pathLower === exactLowerQuery) score += 100
      else if (nameLower === exactLowerQuery) score += 60
    }
    for (var j = 0; j < lowerTerms.length; j++) {
      var idx = nameLower.indexOf(lowerTerms[j])
      if (idx === 0) score += 8
      else if (idx > 0) score += 4
      else score += 1
    }

    out.push({
      path: canonical,
      name: parts.name,
      dir: shortenHome(parts.dir, homeDir),
      isDir: isDir || canonical === "/",
      source: source,
      score: score,
      depth: canonical.length
    })
    if (out.length >= maxItems) break
  }
  return out
}

function sourceRank(source) {
  if (source === "direct") return 0
  if (source === "live") return 1
  return 2
}

function mergeAndRank(directItems, fdItems, plocateItems, maxTotal) {
  var byPath = Object.create(null)
  var combined = []
  var lists = [directItems || [], fdItems || [], plocateItems || []]

  for (var l = 0; l < lists.length; l++) {
    var arr = lists[l]
    for (var i = 0; i < arr.length; i++) {
      var item = arr[i]
      var existing = byPath[item.path]
      if (existing) {
        if (item.isDir && !existing.isDir) existing.isDir = true
        if (item.score > existing.score) existing.score = item.score
        continue
      }
      var copy = {
        path: item.path,
        name: item.name,
        dir: item.dir,
        isDir: !!item.isDir,
        source: item.source,
        score: item.score,
        depth: item.depth
      }
      byPath[copy.path] = copy
      combined.push(copy)
    }
  }

  combined.sort(function(x, y) {
    if (x.score !== y.score) return y.score - x.score
    if (x.depth !== y.depth) return x.depth - y.depth
    var sx = sourceRank(x.source)
    var sy = sourceRank(y.source)
    if (sx !== sy) return sx - sy
    return x.path < y.path ? -1 : (x.path > y.path ? 1 : 0)
  })

  var cap = maxTotal > 0 ? maxTotal : 80
  return combined.length > cap ? combined.slice(0, cap) : combined
}

function drillInText(item) {
  if (!item || !isSafeAbsPath(item.path)) return ""
  if (item.isDir) return item.path === "/" ? "/" : item.path + "/"
  var parts = splitPath(item.path)
  if (!parts.dir) return ""
  return parts.dir === "/" ? "/" : parts.dir + "/"
}
