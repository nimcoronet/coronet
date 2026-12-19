// Coronet / PocketBase Kotlin smoke test.
//
// A single-file, dependency-free Kotlin client using only the JDK (java.net.http)
// and a tiny hand-written JSON parser/serializer. It exercises the PocketBase
// HTTP API the way a Kotlin/Android app would call it directly (no SDK):
//
//   - superuser auth, collection create, user create + password auth + refresh
//   - record CRUD, list with filter/sort/expand/fields/pagination
//   - multipart upload, public download, file token for a protected file
//   - realtime SSE (PB_CONNECT, subscribe, create -> event, disconnect)
//   - batch requests (after enabling settings.batch)
//   - anonymous auth (Coronet extension, with --anonymous)
//
// Usage:
//   java -jar smoke.jar --base http://127.0.0.1:8950 --email a@b.co --password secret [--anonymous]
// Positional args (base, email, password) and env vars SMOKE_BASE_URL, SMOKE_EMAIL,
// SMOKE_PASSWORD are also accepted.
//
// Prints one line per check ("OK <name>" / "FAIL <name>: <detail>") and exits
// non-zero if any check failed.

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.URI
import java.net.URLEncoder
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.nio.charset.StandardCharsets
import java.time.Duration
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

// ---------------------------------------------------------------------------
// Minimal JSON model / parser / serializer

sealed class Json {
    data class Obj(val map: LinkedHashMap<String, Json>) : Json()
    data class Arr(val items: List<Json>) : Json()
    data class Str(val value: String) : Json()
    data class Num(val value: Double, val raw: String) : Json()
    data class Bool(val value: Boolean) : Json()
    object Null : Json()
}

class JsonParseException(message: String) : RuntimeException(message)

class JsonParser(private val src: String) {
    private var i = 0

    fun parse(): Json {
        skipWs()
        val v = parseValue()
        skipWs()
        if (i != src.length) fail("unexpected trailing characters")
        return v
    }

    private fun fail(msg: String): Nothing {
        throw JsonParseException("$msg at offset $i: ${src.substring(maxOf(0, i - 20), minOf(src.length, i + 20))}")
    }

    private fun skipWs() {
        while (i < src.length && src[i] in " \t\r\n") i++
    }

    private fun parseValue(): Json {
        if (i >= src.length) fail("unexpected end of input")
        return when (src[i]) {
            '{' -> parseObject()
            '[' -> parseArray()
            '"' -> Json.Str(parseString())
            't' -> { expectLiteral("true"); Json.Bool(true) }
            'f' -> { expectLiteral("false"); Json.Bool(false) }
            'n' -> { expectLiteral("null"); Json.Null }
            '-', in '0'..'9' -> parseNumber()
            else -> fail("unexpected character '${src[i]}'")
        }
    }

    private fun expectLiteral(lit: String) {
        if (!src.startsWith(lit, i)) fail("expected $lit")
        i += lit.length
    }

    private fun parseObject(): Json.Obj {
        i++ // '{'
        val map = LinkedHashMap<String, Json>()
        skipWs()
        if (i < src.length && src[i] == '}') { i++; return Json.Obj(map) }
        while (true) {
            skipWs()
            if (i >= src.length || src[i] != '"') fail("expected object key")
            val key = parseString()
            skipWs()
            if (i >= src.length || src[i] != ':') fail("expected ':'")
            i++
            skipWs()
            map[key] = parseValue()
            skipWs()
            if (i >= src.length) fail("unterminated object")
            when (src[i]) {
                ',' -> i++
                '}' -> { i++; return Json.Obj(map) }
                else -> fail("expected ',' or '}'")
            }
        }
    }

    private fun parseArray(): Json.Arr {
        i++ // '['
        val items = ArrayList<Json>()
        skipWs()
        if (i < src.length && src[i] == ']') { i++; return Json.Arr(items) }
        while (true) {
            skipWs()
            items.add(parseValue())
            skipWs()
            if (i >= src.length) fail("unterminated array")
            when (src[i]) {
                ',' -> i++
                ']' -> { i++; return Json.Arr(items) }
                else -> fail("expected ',' or ']'")
            }
        }
    }

    private fun parseString(): String {
        i++ // opening quote
        val sb = StringBuilder()
        while (i < src.length) {
            val c = src[i++]
            when (c) {
                '"' -> return sb.toString()
                '\\' -> {
                    if (i >= src.length) fail("unterminated escape")
                    when (val e = src[i++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (i + 4 > src.length) fail("bad unicode escape")
                            val hex = src.substring(i, i + 4)
                            val code = hex.toIntOrNull(16) ?: fail("bad unicode escape")
                            sb.append(code.toChar())
                            i += 4
                        }
                        else -> fail("bad escape '\\$e'")
                    }
                }
                else -> sb.append(c)
            }
        }
        fail("unterminated string")
    }

    private fun parseNumber(): Json.Num {
        val start = i
        if (src[i] == '-') i++
        if (i >= src.length || src[i] !in '0'..'9') fail("bad number")
        if (src[i] == '0') {
            i++
        } else {
            while (i < src.length && src[i] in '0'..'9') i++
        }
        if (i < src.length && src[i] == '.') {
            i++
            if (i >= src.length || src[i] !in '0'..'9') fail("bad number fraction")
            while (i < src.length && src[i] in '0'..'9') i++
        }
        if (i < src.length && (src[i] == 'e' || src[i] == 'E')) {
            i++
            if (i < src.length && (src[i] == '+' || src[i] == '-')) i++
            if (i >= src.length || src[i] !in '0'..'9') fail("bad number exponent")
            while (i < src.length && src[i] in '0'..'9') i++
        }
        val raw = src.substring(start, i)
        val d = raw.toDoubleOrNull() ?: fail("bad number '$raw'")
        return Json.Num(d, raw)
    }
}

object JsonWriter {
    fun write(v: Json): String {
        val sb = StringBuilder()
        writeTo(v, sb)
        return sb.toString()
    }

    private fun writeTo(v: Json, sb: StringBuilder) {
        when (v) {
            is Json.Obj -> {
                sb.append('{')
                var first = true
                for ((k, value) in v.map) {
                    if (!first) sb.append(',')
                    first = false
                    writeString(k, sb)
                    sb.append(':')
                    writeTo(value, sb)
                }
                sb.append('}')
            }
            is Json.Arr -> {
                sb.append('[')
                v.items.forEachIndexed { idx, item ->
                    if (idx > 0) sb.append(',')
                    writeTo(item, sb)
                }
                sb.append(']')
            }
            is Json.Str -> writeString(v.value, sb)
            is Json.Num -> sb.append(v.raw)
            is Json.Bool -> sb.append(if (v.value) "true" else "false")
            Json.Null -> sb.append("null")
        }
    }

    private fun writeString(s: String, sb: StringBuilder) {
        sb.append('"')
        for (c in s) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                else -> if (c.code < 0x20) sb.append("\\u%04x".format(c.code)) else sb.append(c)
            }
        }
        sb.append('"')
    }
}

fun jObj(vararg pairs: Pair<String, Json>): Json.Obj {
    val m = LinkedHashMap<String, Json>()
    for ((k, v) in pairs) m[k] = v
    return Json.Obj(m)
}

fun jArr(vararg items: Json): Json.Arr = Json.Arr(items.toList())
fun jStr(s: String): Json.Str = Json.Str(s)
fun jNum(n: Int): Json.Num = Json.Num(n.toDouble(), n.toString())
fun jNum(n: Long): Json.Num = Json.Num(n.toDouble(), n.toString())
fun jNum(n: Double): Json.Num = Json.Num(n, n.toString())
fun jBool(b: Boolean): Json.Bool = Json.Bool(b)

fun Json.Obj.reqStr(key: String): String =
    (map[key] as? Json.Str)?.value ?: throw CheckFailure("missing string field '$key' in ${JsonWriter.write(this).take(300)}")

fun Json.Obj.reqInt(key: String): Long =
    (map[key] as? Json.Num)?.value?.toLong() ?: throw CheckFailure("missing number field '$key' in ${JsonWriter.write(this).take(300)}")

fun Json.Obj.reqBool(key: String): Boolean =
    (map[key] as? Json.Bool)?.value ?: throw CheckFailure("missing bool field '$key' in ${JsonWriter.write(this).take(300)}")

fun Json.Obj.reqObj(key: String): Json.Obj =
    map[key] as? Json.Obj ?: throw CheckFailure("missing object field '$key' in ${JsonWriter.write(this).take(300)}")

fun Json.Obj.reqArr(key: String): Json.Arr =
    map[key] as? Json.Arr ?: throw CheckFailure("missing array field '$key' in ${JsonWriter.write(this).take(300)}")

// ---------------------------------------------------------------------------
// HTTP helpers

class CheckFailure(message: String) : RuntimeException(message)

fun checkTrue(cond: Boolean, msg: String) {
    if (!cond) throw CheckFailure(msg)
}

class Resp(val status: Int, val bodyBytes: ByteArray) {
    fun text(): String = String(bodyBytes, StandardCharsets.UTF_8)
    fun json(): Json = JsonParser(text()).parse()
    fun obj(): Json.Obj = json() as? Json.Obj ?: throw CheckFailure("expected JSON object, got ${text().take(300)}")
    fun arr(): Json.Arr = json() as? Json.Arr ?: throw CheckFailure("expected JSON array, got ${text().take(300)}")
}

class SmokeClient(val baseUrl: String) {
    private val http: HttpClient = HttpClient.newBuilder()
        .connectTimeout(Duration.ofSeconds(10))
        .version(HttpClient.Version.HTTP_1_1)
        .build()

    fun request(
        method: String,
        path: String,
        body: ByteArray? = null,
        headers: Map<String, String> = emptyMap(),
    ): Resp {
        val hs = LinkedHashMap<String, String>()
        hs["Accept"] = "application/json"
        hs.putAll(headers)
        val builder = HttpRequest.newBuilder(URI.create(baseUrl + path))
            .timeout(Duration.ofSeconds(30))
        for ((k, v) in hs) builder.header(k, v)
        val publisher = if (body != null) HttpRequest.BodyPublishers.ofByteArray(body) else HttpRequest.BodyPublishers.noBody()
        builder.method(method, publisher)
        val resp = http.send(builder.build(), HttpResponse.BodyHandlers.ofByteArray())
        return Resp(resp.statusCode(), resp.body())
    }

    fun jsonRequest(
        method: String,
        path: String,
        payload: Json? = null,
        token: String? = null,
        extraHeaders: Map<String, String> = emptyMap(),
    ): Resp {
        val headers = LinkedHashMap<String, String>()
        if (token != null) headers["Authorization"] = token
        if (payload != null) headers["Content-Type"] = "application/json"
        headers.putAll(extraHeaders)
        val body = payload?.let { JsonWriter.write(it).toByteArray(StandardCharsets.UTF_8) }
        return request(method, path, body, headers)
    }

    fun openSse(path: String): Pair<HttpResponse<InputStream>, HttpClient> {
        val req = HttpRequest.newBuilder(URI.create(baseUrl + path))
            .header("Accept", "text/event-stream")
            .GET()
            .build()
        val resp = http.send(req, HttpResponse.BodyHandlers.ofInputStream())
        return resp to http
    }
}

fun expectStatus(r: Resp, expected: Int, what: String) {
    if (r.status != expected) {
        throw CheckFailure("$what: expected HTTP $expected, got ${r.status}: ${r.text().take(500)}")
    }
}

fun enc(v: String): String =
    URLEncoder.encode(v, StandardCharsets.UTF_8).replace("+", "%20")

// ---------------------------------------------------------------------------
// Multipart helper

class Part(
    val name: String,
    val data: ByteArray,
    val filename: String? = null,
    val contentType: String? = null,
)

fun textPart(name: String, value: String): Part =
    Part(name, value.toByteArray(StandardCharsets.UTF_8))

fun buildMultipart(parts: List<Part>): Pair<ByteArray, String> {
    val boundary = "----CoronetKotlinSmoke" + System.nanoTime()
    val out = ByteArrayOutputStream()
    fun writeStr(s: String) = out.write(s.toByteArray(StandardCharsets.UTF_8))
    for (p in parts) {
        writeStr("--$boundary\r\n")
        if (p.filename != null) {
            writeStr("Content-Disposition: form-data; name=\"${p.name}\"; filename=\"${p.filename}\"\r\n")
            writeStr("Content-Type: ${p.contentType ?: "application/octet-stream"}\r\n\r\n")
        } else {
            writeStr("Content-Disposition: form-data; name=\"${p.name}\"\r\n\r\n")
        }
        out.write(p.data)
        writeStr("\r\n")
    }
    writeStr("--$boundary--\r\n")
    return out.toByteArray() to boundary
}

// ---------------------------------------------------------------------------
// SSE frame reader

data class SseFrame(val event: String, val data: String, val id: String)

class SseReader(stream: InputStream) {
    private val frames = LinkedBlockingQueue<SseFrame>()
    private val thread: Thread = Thread {
        try {
            stream.bufferedReader(StandardCharsets.UTF_8).use { br ->
                var event = ""
                var data = ""
                var id = ""
                var any = false
                while (true) {
                    val line = br.readLine() ?: break
                    if (line.isEmpty()) {
                        if (any) frames.put(SseFrame(event, data, id))
                        event = ""
                        data = ""
                        id = ""
                        any = false
                    } else if (line.startsWith("event:")) {
                        event = line.substring(6)
                        any = true
                    } else if (line.startsWith("data:")) {
                        data = line.substring(5)
                        any = true
                    } else if (line.startsWith("id:")) {
                        id = line.substring(3)
                        any = true
                    }
                }
            }
        } catch (_: Throwable) {
            // stream closed / disconnected
        }
    }.apply { isDaemon = true; name = "sse-reader" }

    fun start() = thread.start()

    fun awaitFrame(timeoutMs: Long, description: String, predicate: (SseFrame) -> Boolean): SseFrame {
        val deadline = System.nanoTime() + timeoutMs * 1_000_000L
        while (true) {
            val remainingMs = (deadline - System.nanoTime()) / 1_000_000L
            if (remainingMs <= 0) throw CheckFailure("timed out waiting for $description")
            val frame = frames.poll(remainingMs, TimeUnit.MILLISECONDS) ?: continue
            if (predicate(frame)) return frame
        }
    }
}

// ---------------------------------------------------------------------------
// Main smoke scenario

class SmokeConfig(
    val baseUrl: String,
    val email: String,
    val password: String,
    val anonymous: Boolean,
)

fun parseConfig(args: Array<String>): SmokeConfig {
    var base = System.getenv("SMOKE_BASE_URL") ?: ""
    var email = System.getenv("SMOKE_EMAIL") ?: ""
    var password = System.getenv("SMOKE_PASSWORD") ?: ""
    var anonymous = false
    val positional = ArrayList<String>()
    var i = 0
    while (i < args.size) {
        when (args[i]) {
            "--base", "--url" -> {
                if (i + 1 >= args.size) throw IllegalArgumentException("missing value for ${args[i]}")
                base = args[++i]
            }
            "--email", "--identity" -> {
                if (i + 1 >= args.size) throw IllegalArgumentException("missing value for ${args[i]}")
                email = args[++i]
            }
            "--password" -> {
                if (i + 1 >= args.size) throw IllegalArgumentException("missing value for --password")
                password = args[++i]
            }
            "--anonymous" -> anonymous = true
            else -> {
                if (args[i].startsWith("--")) throw IllegalArgumentException("unknown option ${args[i]}")
                positional.add(args[i])
            }
        }
        i++
    }
    if (base.isEmpty() && positional.isNotEmpty()) base = positional.removeAt(0)
    if (email.isEmpty() && positional.isNotEmpty()) email = positional.removeAt(0)
    if (password.isEmpty() && positional.isNotEmpty()) password = positional.removeAt(0)
    if (base.isBlank() || email.isBlank() || password.isBlank()) {
        throw IllegalArgumentException(
            "usage: java -jar smoke.jar --base URL --email EMAIL --password PASSWORD [--anonymous] " +
                "(or SMOKE_BASE_URL / SMOKE_EMAIL / SMOKE_PASSWORD env vars)")
    }
    return SmokeConfig(base.trimEnd('/'), email, password, anonymous)
}

fun main(args: Array<String>) {
    val cfg = try {
        parseConfig(args)
    } catch (e: Exception) {
        System.err.println("ERROR: ${e.message}")
        kotlin.system.exitProcess(2)
    }
    val runner = SmokeRunner(cfg)
    val failed = runner.run()
    if (failed > 0) {
        println("FAILED $failed check(s)")
        kotlin.system.exitProcess(1)
    }
}

class SmokeRunner(private val cfg: SmokeConfig) {
    private val client = SmokeClient(cfg.baseUrl)
    private val userEmail = "kotlin-smoke-user@example.com"
    private val userPassword = "smoke-password-123"
    private val collectionName = "smoke_items"

    private var superToken = ""
    private var collectionId = ""
    private var userId = ""
    private var userToken = ""
    private var recA = ""
    private var recB = ""
    private var recC = ""
    private var fileRecId = ""
    private var publicFileName = ""
    private var protectedFileName = ""
    private var upgradedEmail = "kotlin-smoke-upgraded@example.com"

    private var failures = 0

    private fun check(name: String, block: () -> Unit) {
        try {
            block()
            println("OK $name")
        } catch (t: Throwable) {
            failures++
            val detail = (t.message ?: t.javaClass.simpleName).replace("\n", " ")
            println("FAIL $name: $detail")
        }
    }

    fun run(): Int {
        check("superuser_auth") { superuserAuth() }
        check("collection_create") { createCollection() }
        check("user_create") { createUser() }
        check("user_auth_password") { authUserPassword() }
        check("token_refresh") { refreshToken() }
        check("authorization_token_header") { authHeaderRequest() }
        check("record_create") { createRecords() }
        check("list_filter_sort_expand_fields") { listFiltered() }
        check("list_pagination") { listPagination() }
        check("record_view") { viewRecord() }
        check("record_update") { updateRecord() }
        check("multipart_upload_download") { uploadAndDownload() }
        check("protected_file_token") { protectedFileToken() }
        check("realtime_sse") { realtime() }
        check("batch_request") { batchRequest() }
        check("record_delete") { deleteRecord() }
        if (cfg.anonymous) {
            check("anonymous_auth") { anonymousAuth() }
            check("anonymous_use_token") { anonymousUseToken() }
            check("anonymous_upgrade") { anonymousUpgrade() }
            check("anonymous_old_token_rejected") { anonymousOldTokenRejected() }
            check("anonymous_password_login") { anonymousPasswordLogin() }
        }
        return failures
    }

    private fun superuserAuth() {
        val r = client.jsonRequest(
            "POST",
            "/api/collections/_superusers/auth-with-password",
            jObj("identity" to jStr(cfg.email), "password" to jStr(cfg.password)),
        )
        expectStatus(r, 200, "POST /api/collections/_superusers/auth-with-password")
        val o = r.obj()
        superToken = o.reqStr("token")
        checkTrue(superToken.isNotEmpty(), "empty superuser token")
        val rec = o.reqObj("record")
        checkTrue(rec.reqStr("id").isNotEmpty(), "missing superuser record id")
        checkTrue(rec.reqStr("collectionName") == "_superusers", "collectionName != _superusers: ${rec.reqStr("collectionName")}")
    }

    private fun createCollection() {
        val usersResp = client.jsonRequest("GET", "/api/collections/users", token = superToken)
        expectStatus(usersResp, 200, "GET /api/collections/users")
        val usersCol = usersResp.obj()
        val usersCollectionId = usersCol.reqStr("id")

        val payload = jObj(
            "name" to jStr(collectionName),
            "type" to jStr("base"),
            "listRule" to jStr(""),
            "viewRule" to jStr("owner = @request.auth.id"),
            "fields" to jArr(
                jObj("name" to jStr("title"), "type" to jStr("text"), "required" to jBool(true)),
                jObj("name" to jStr("count"), "type" to jStr("number")),
                jObj("name" to jStr("active"), "type" to jStr("bool")),
                jObj(
                    "name" to jStr("owner"),
                    "type" to jStr("relation"),
                    "collectionId" to jStr(usersCollectionId),
                    "maxSelect" to jNum(1),
                ),
                jObj(
                    "name" to jStr("doc"),
                    "type" to jStr("file"),
                    "maxSelect" to jNum(1),
                    "maxSize" to jNum(100000),
                ),
                jObj(
                    "name" to jStr("secret"),
                    "type" to jStr("file"),
                    "maxSelect" to jNum(1),
                    "maxSize" to jNum(100000),
                    "protected" to jBool(true),
                ),
            ),
        )
        val r = client.jsonRequest("POST", "/api/collections", payload, token = superToken)
        expectStatus(r, 200, "POST /api/collections")
        val col = r.obj()
        collectionId = col.reqStr("id")
        checkTrue(collectionId.isNotEmpty(), "empty collection id")
        checkTrue(col.reqStr("name") == collectionName, "collection name mismatch")
        val names = col.reqArr("fields").items.map { (it as Json.Obj).reqStr("name") }
        checkTrue(names.containsAll(listOf("title", "count", "active", "owner", "doc", "secret")), "missing fields: $names")
    }

    private fun createUser() {
        // Guest sign-up on the default users collection.
        val r = client.jsonRequest(
            "POST",
            "/api/collections/users/records",
            jObj(
                "email" to jStr(userEmail),
                "password" to jStr(userPassword),
                "passwordConfirm" to jStr(userPassword),
                "name" to jStr("Kotlin Smoke"),
            ),
        )
        expectStatus(r, 200, "POST /api/collections/users/records")
        val rec = r.obj()
        userId = rec.reqStr("id")
        checkTrue(userId.isNotEmpty(), "empty user id")
        checkTrue(rec.reqStr("name") == "Kotlin Smoke", "user name mismatch")
    }

    private fun authUserPassword() {
        val r = client.jsonRequest(
            "POST",
            "/api/collections/users/auth-with-password",
            jObj("identity" to jStr(userEmail), "password" to jStr(userPassword)),
        )
        expectStatus(r, 200, "POST /api/collections/users/auth-with-password")
        val o = r.obj()
        userToken = o.reqStr("token")
        checkTrue(userToken.isNotEmpty(), "empty user token")
        checkTrue(o.reqObj("record").reqStr("id") == userId, "auth record id mismatch")
    }

    private fun refreshToken() {
        val r = client.jsonRequest("POST", "/api/collections/users/auth-refresh", token = userToken)
        expectStatus(r, 200, "POST /api/collections/users/auth-refresh")
        val o = r.obj()
        val refreshed = o.reqStr("token")
        checkTrue(refreshed.isNotEmpty(), "empty refreshed token")
        checkTrue(o.reqObj("record").reqStr("id") == userId, "refreshed record id mismatch")
        userToken = refreshed
    }

    private fun authHeaderRequest() {
        // Raw token in the Authorization header, exactly "Authorization: <token>".
        val r = client.jsonRequest("GET", "/api/collections/users/records/$userId", token = userToken)
        expectStatus(r, 200, "GET /api/collections/users/records/{id} with user token")
        val rec = r.obj()
        checkTrue(rec.reqStr("id") == userId, "record id mismatch")
        checkTrue(rec.reqStr("email") == userEmail, "record email mismatch: ${rec.map["email"]}")
    }

    private fun createRecords() {
        fun create(title: String, count: Int, active: Boolean): String {
            val r = client.jsonRequest(
                "POST",
                "/api/collections/$collectionName/records",
                jObj(
                    "title" to jStr(title),
                    "count" to jNum(count),
                    "active" to jBool(active),
                    "owner" to jStr(userId),
                ),
                token = superToken,
            )
            expectStatus(r, 200, "POST /api/collections/$collectionName/records")
            val rec = r.obj()
            checkTrue(rec.reqStr("title") == title, "title mismatch")
            checkTrue(rec.reqInt("count") == count.toLong(), "count mismatch")
            checkTrue(rec.reqBool("active") == active, "active mismatch")
            return rec.reqStr("id")
        }
        recA = create("alpha", 1, true)
        recB = create("beta", 2, false)
        recC = create("gamma", 3, true)
        checkTrue(recA.isNotEmpty() && recB.isNotEmpty() && recC.isNotEmpty(), "empty record id")
    }

    private fun listFiltered() {
        val filter = "count >= 2"
        val fields = "id,title,count,expand.owner.email"
        val path = "/api/collections/$collectionName/records" +
            "?page=1&perPage=10" +
            "&filter=${enc(filter)}" +
            "&sort=${enc("-count")}" +
            "&expand=${enc("owner")}" +
            "&fields=${enc(fields)}"
        val r = client.jsonRequest("GET", path, token = superToken)
        expectStatus(r, 200, "GET list filter/sort/expand/fields")
        val o = r.obj()
        checkTrue(o.reqInt("totalItems") == 2L, "totalItems expected 2 got ${o.reqInt("totalItems")}")
        checkTrue(o.reqInt("page") == 1L, "page expected 1")
        val items = o.reqArr("items").items
        checkTrue(items.size == 2, "expected 2 items got ${items.size}")
        val first = items[0] as Json.Obj
        val second = items[1] as Json.Obj
        checkTrue(first.reqStr("title") == "gamma", "first item expected gamma got ${first.reqStr("title")}")
        checkTrue(second.reqStr("title") == "beta", "second item expected beta got ${second.reqStr("title")}")
        checkTrue(first.reqInt("count") == 3L, "first count expected 3")
        // ?fields= must pick only the requested keys (plus expand)
        checkTrue(!first.map.containsKey("active"), "fields picker leaked 'active'")
        checkTrue(!first.map.containsKey("owner"), "fields picker leaked 'owner'")
        val expandOwner = first.reqObj("expand").reqObj("owner")
        checkTrue(expandOwner.reqStr("email") == userEmail, "expanded owner email mismatch")
    }

    private fun listPagination() {
        val r1 = client.jsonRequest(
            "GET",
            "/api/collections/$collectionName/records?page=1&perPage=2&sort=${enc("count")}",
            token = superToken,
        )
        expectStatus(r1, 200, "GET list page 1")
        val o1 = r1.obj()
        checkTrue(o1.reqInt("totalItems") == 3L, "totalItems expected 3 got ${o1.reqInt("totalItems")}")
        checkTrue(o1.reqInt("totalPages") == 2L, "totalPages expected 2 got ${o1.reqInt("totalPages")}")
        checkTrue(o1.reqInt("perPage") == 2L, "perPage expected 2")
        val items1 = o1.reqArr("items").items.map { (it as Json.Obj).reqStr("title") }
        checkTrue(items1 == listOf("alpha", "beta"), "page 1 expected [alpha, beta] got $items1")

        val r2 = client.jsonRequest(
            "GET",
            "/api/collections/$collectionName/records?page=2&perPage=2&sort=${enc("count")}",
            token = superToken,
        )
        expectStatus(r2, 200, "GET list page 2")
        val o2 = r2.obj()
        val items2 = o2.reqArr("items").items.map { (it as Json.Obj).reqStr("title") }
        checkTrue(items2 == listOf("gamma"), "page 2 expected [gamma] got $items2")
    }

    private fun viewRecord() {
        val r = client.jsonRequest("GET", "/api/collections/$collectionName/records/$recA", token = superToken)
        expectStatus(r, 200, "GET record")
        val rec = r.obj()
        checkTrue(rec.reqStr("id") == recA, "record id mismatch")
        checkTrue(rec.reqStr("title") == "alpha", "title mismatch")
        checkTrue(rec.reqInt("count") == 1L, "count mismatch")
        checkTrue(rec.reqBool("active"), "active mismatch")
        checkTrue(rec.reqStr("owner") == userId, "owner mismatch")
    }

    private fun updateRecord() {
        val r = client.jsonRequest(
            "PATCH",
            "/api/collections/$collectionName/records/$recA",
            jObj(
                "title" to jStr("alpha updated"),
                "count" to jNum(10),
                "active" to jBool(false),
            ),
            token = superToken,
        )
        expectStatus(r, 200, "PATCH record")
        val rec = r.obj()
        checkTrue(rec.reqStr("title") == "alpha updated", "updated title mismatch")
        checkTrue(rec.reqInt("count") == 10L, "updated count mismatch")
        checkTrue(!rec.reqBool("active"), "updated active mismatch")
    }

    private fun uploadAndDownload() {
        val publicBytes = "hello from Kotlin smoke test\n".toByteArray(StandardCharsets.UTF_8)
        val secretBytes = "top secret Kotlin smoke bytes\n".toByteArray(StandardCharsets.UTF_8)
        val (body, boundary) = buildMultipart(
            listOf(
                textPart("title", "file record"),
                textPart("count", "5"),
                textPart("active", "true"),
                textPart("owner", userId),
                Part("doc", publicBytes, "hello.txt", "text/plain"),
                Part("secret", secretBytes, "secret.txt", "text/plain"),
            ),
        )
        val r = client.request(
            "POST",
            "/api/collections/$collectionName/records",
            body,
            mapOf(
                "Authorization" to superToken,
                "Content-Type" to "multipart/form-data; boundary=$boundary",
            ),
        )
        expectStatus(r, 200, "POST multipart record")
        val rec = r.obj()
        fileRecId = rec.reqStr("id")
        checkTrue(fileRecId.isNotEmpty(), "empty uploaded record id")
        checkTrue(rec.reqStr("title") == "file record", "multipart title mismatch")
        checkTrue(rec.reqInt("count") == 5L, "multipart count mismatch")
        checkTrue(rec.reqBool("active"), "multipart active mismatch")
        publicFileName = rec.reqStr("doc")
        protectedFileName = rec.reqStr("secret")
        checkTrue(publicFileName.isNotEmpty(), "stored doc filename empty")
        checkTrue(protectedFileName.isNotEmpty(), "stored secret filename empty")

        val dl = client.request(
            "GET",
            "/api/files/$collectionName/$fileRecId/${enc(publicFileName)}",
        )
        expectStatus(dl, 200, "GET public file")
        checkTrue(dl.bodyBytes.contentEquals(publicBytes), "downloaded public bytes differ from uploaded bytes")
    }

    private fun protectedFileToken() {
        checkTrue(fileRecId.isNotEmpty(), "no uploaded record")
        val tokenResp = client.jsonRequest("POST", "/api/files/token", token = userToken)
        expectStatus(tokenResp, 200, "POST /api/files/token")
        val fileToken = tokenResp.obj().reqStr("token")
        checkTrue(fileToken.isNotEmpty(), "empty file token")

        val path = "/api/files/$collectionName/$fileRecId/${enc(protectedFileName)}"
        val noToken = client.request("GET", path)
        expectStatus(noToken, 404, "GET protected file without token")

        val withToken = client.request("GET", "$path?token=${enc(fileToken)}")
        expectStatus(withToken, 200, "GET protected file with token")
        val expected = "top secret Kotlin smoke bytes\n".toByteArray(StandardCharsets.UTF_8)
        checkTrue(withToken.bodyBytes.contentEquals(expected), "downloaded protected bytes differ")
    }

    private fun realtime() {
        val (resp, _) = client.openSse("/api/realtime")
        checkTrue(resp.statusCode() == 200, "realtime GET expected 200 got ${resp.statusCode()}")
        val stream = resp.body()
        val reader = SseReader(stream)
        reader.start()
        try {
            val connect = reader.awaitFrame(5000, "PB_CONNECT") { it.event == "PB_CONNECT" }
            val connectData = JsonParser(connect.data).parse() as Json.Obj
            val clientId = connectData.reqStr("clientId")
            checkTrue(clientId.isNotEmpty(), "empty realtime clientId")
            checkTrue(connect.id == clientId, "SSE id header != clientId")

            val sub = client.jsonRequest(
                "POST",
                "/api/realtime",
                jObj("clientId" to jStr(clientId), "subscriptions" to jArr(jStr("$collectionName/*"))),
                token = superToken,
            )
            expectStatus(sub, 204, "POST /api/realtime subscribe")

            val created = client.jsonRequest(
                "POST",
                "/api/collections/$collectionName/records",
                jObj(
                    "title" to jStr("realtime event"),
                    "count" to jNum(42),
                    "active" to jBool(true),
                    "owner" to jStr(userId),
                ),
                token = superToken,
            )
            expectStatus(created, 200, "POST record for realtime")
            val createdId = created.obj().reqStr("id")

            val frame = reader.awaitFrame(5000, "realtime create event") { f ->
                if (f.event != "$collectionName/*") return@awaitFrame false
                val d = JsonParser(f.data).parse() as? Json.Obj ?: return@awaitFrame false
                d.map["action"] == jStr("create") &&
                    (d.map["record"] as? Json.Obj)?.map?.get("id") == jStr(createdId)
            }
            checkTrue(frame.event == "$collectionName/*", "unexpected event name ${frame.event}")
            val eventData = JsonParser(frame.data).parse() as Json.Obj
            checkTrue(eventData.reqStr("action") == "create", "event action mismatch")
            val eventRec = eventData.reqObj("record")
            checkTrue(eventRec.reqStr("id") == createdId, "event record id mismatch")
            checkTrue(eventRec.reqStr("title") == "realtime event", "event record title mismatch")
            checkTrue(eventRec.reqInt("count") == 42L, "event record count mismatch")
        } finally {
            // Disconnect: closing the response body stream closes the SSE connection.
            try { stream.close() } catch (_: Throwable) {}
        }
    }

    private fun batchRequest() {
        val settingsResp = client.jsonRequest(
            "PATCH",
            "/api/settings",
            jObj("batch" to jObj("enabled" to jBool(true))),
            token = superToken,
        )
        expectStatus(settingsResp, 200, "PATCH /api/settings enable batch")
        checkTrue(settingsResp.obj().reqObj("batch").reqBool("enabled"), "batch.enabled not true")

        val batch = jObj(
            "requests" to jArr(
                jObj(
                    "method" to jStr("POST"),
                    "url" to jStr("/api/collections/$collectionName/records"),
                    "body" to jObj(
                        "title" to jStr("batch created"),
                        "count" to jNum(50),
                        "active" to jBool(true),
                    ),
                ),
                jObj(
                    "method" to jStr("PATCH"),
                    "url" to jStr("/api/collections/$collectionName/records/$recC"),
                    "body" to jObj("count" to jNum(30)),
                ),
                jObj(
                    "method" to jStr("DELETE"),
                    "url" to jStr("/api/collections/$collectionName/records/$recB"),
                ),
            ),
        )
        val r = client.jsonRequest("POST", "/api/batch", batch, token = superToken)
        expectStatus(r, 200, "POST /api/batch")
        val results = r.arr().items
        checkTrue(results.size == 3, "batch expected 3 results got ${results.size}")
        val r0 = results[0] as Json.Obj
        val r1 = results[1] as Json.Obj
        val r2 = results[2] as Json.Obj
        checkTrue(r0.reqInt("status") == 200L, "batch[0] status expected 200 got ${r0.reqInt("status")}")
        checkTrue(r0.reqObj("body").reqStr("title") == "batch created", "batch[0] body title mismatch")
        checkTrue(r1.reqInt("status") == 200L, "batch[1] status expected 200 got ${r1.reqInt("status")}")
        checkTrue(r1.reqObj("body").reqInt("count") == 30L, "batch[1] body count mismatch")
        checkTrue(r2.reqInt("status") == 204L, "batch[2] status expected 204 got ${r2.reqInt("status")}")
        checkTrue(r2.map["body"] == Json.Null, "batch[2] body expected null")

        val deleted = client.jsonRequest("GET", "/api/collections/$collectionName/records/$recB", token = superToken)
        expectStatus(deleted, 404, "batch delete effect")
        val updated = client.jsonRequest("GET", "/api/collections/$collectionName/records/$recC", token = superToken)
        expectStatus(updated, 200, "batch update effect")
        checkTrue(updated.obj().reqInt("count") == 30L, "batch update not applied")
    }

    private fun deleteRecord() {
        val r = client.jsonRequest(
            "DELETE",
            "/api/collections/$collectionName/records/$recA",
            token = superToken,
        )
        expectStatus(r, 204, "DELETE record")
        val gone = client.jsonRequest("GET", "/api/collections/$collectionName/records/$recA", token = superToken)
        expectStatus(gone, 404, "GET deleted record")
    }

    private var anonToken = ""
    private var anonRecordId = ""
    private var upgradedToken = ""

    private fun anonymousAuth() {
        val r = client.jsonRequest("POST", "/api/collections/users/auth-anonymous")
        expectStatus(r, 200, "POST /api/collections/users/auth-anonymous")
        val o = r.obj()
        anonToken = o.reqStr("token")
        checkTrue(anonToken.isNotEmpty(), "empty anonymous token")
        val rec = o.reqObj("record")
        anonRecordId = rec.reqStr("id")
        checkTrue(anonRecordId.isNotEmpty(), "empty anonymous record id")
        checkTrue(rec.reqBool("anonymous"), "anonymous field not true")
        checkTrue(rec.reqStr("email").isEmpty(), "anonymous email should be empty")
    }

    private fun anonymousUseToken() {
        checkTrue(anonToken.isNotEmpty(), "no anonymous token")
        val r = client.jsonRequest("GET", "/api/collections/users/records/$anonRecordId", token = anonToken)
        expectStatus(r, 200, "GET own anonymous record with token")
        val rec = r.obj()
        checkTrue(rec.reqStr("id") == anonRecordId, "anonymous record id mismatch")
        checkTrue(rec.reqBool("anonymous"), "anonymous flag not true")
    }

    private fun anonymousUpgrade() {
        checkTrue(anonToken.isNotEmpty(), "no anonymous token")
        val newPassword = "upgraded-password-123"
        val r = client.jsonRequest(
            "POST",
            "/api/collections/users/upgrade-anonymous",
            jObj(
                "email" to jStr(upgradedEmail),
                "password" to jStr(newPassword),
                "passwordConfirm" to jStr(newPassword),
            ),
            token = anonToken,
        )
        expectStatus(r, 200, "POST /api/collections/users/upgrade-anonymous")
        val o = r.obj()
        upgradedToken = o.reqStr("token")
        checkTrue(upgradedToken.isNotEmpty(), "empty upgraded token")
        checkTrue(upgradedToken != anonToken, "upgraded token should differ from anonymous token")
        val rec = o.reqObj("record")
        checkTrue(rec.reqStr("id") == anonRecordId, "upgraded record id changed")
        checkTrue(!rec.reqBool("anonymous"), "anonymous flag not cleared")
        checkTrue(rec.reqStr("email") == upgradedEmail, "upgraded email mismatch")
    }

    private fun anonymousOldTokenRejected() {
        checkTrue(anonToken.isNotEmpty(), "no anonymous token")
        val r = client.jsonRequest("GET", "/api/collections/users/records/$anonRecordId", token = anonToken)
        expectStatus(r, 401, "GET with old anonymous token after upgrade")
        val refresh = client.jsonRequest("POST", "/api/collections/users/auth-refresh", token = anonToken)
        expectStatus(refresh, 401, "auth-refresh with old anonymous token after upgrade")
    }

    private fun anonymousPasswordLogin() {
        val newPassword = "upgraded-password-123"
        val r = client.jsonRequest(
            "POST",
            "/api/collections/users/auth-with-password",
            jObj("identity" to jStr(upgradedEmail), "password" to jStr(newPassword)),
        )
        expectStatus(r, 200, "POST auth-with-password after upgrade")
        val o = r.obj()
        val token = o.reqStr("token")
        checkTrue(token.isNotEmpty(), "empty password login token")
        val rec = o.reqObj("record")
        checkTrue(rec.reqStr("id") == anonRecordId, "password login record id mismatch")
        checkTrue(!rec.reqBool("anonymous"), "logged in record still anonymous")
    }
}
