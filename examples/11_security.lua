-- Security/JWT demo: a stripped-down auth service in the RealWorld style.
-- Two hardcoded users, no database, loopback only. Password hashing is
-- Argon2id via lunet.security.pwhash_str (inlined, same as the RealWorld
-- app/password.lua) and tokens are JWT HS256 via lunet.security.jwt.
--
-- Routes:
--   POST /login   {"user":{"email":...,"password":...}} -> {"user":{"email":...,"token":...}}
--   GET  /me      Authorization: Bearer <token>          -> {"user":{"email":...}}
--
-- Users: alice@example.com and bob@example.com; password = the email.
--
-- Run: xmake build-release && xmake build-crypto && \
--      export LUNET_CRYPTO_LIB=$PWD/ext/crypto/target/release/liblunet_crypto.dylib && \
--      "$LUNET_BIN" examples/11_security.lua
-- Use the .so spelling on Linux; on a release archive no env var is
-- needed because the cdylib ships co-located in lunet/.
-- Then in another shell:
--   curl -s -X POST localhost:18084/login \
--        -H 'Content-Type: application/json' \
--        -d '{"user":{"email":"alice@example.com","password":"alice@example.com"}}'
--   TOKEN=... (from the previous response)
--   curl -s localhost:18084/me -H "Authorization: Bearer $TOKEN"
local json = require("lunet.jsonic")
local security = require("lunet.security")
local lunet = require("lunet")
local socket = require("lunet.socket")
local http = require("lunet.http")
local http_context = require("lunet.http_context")
local router = require("lunet.http_router")

local PORT = 18084
local JWT_SECRET = "demo-secret-do-not-use-in-prod"
local JWT_EXPIRY = 3600

-- Hardcoded users. Password = the email; hashed with Argon2id at load,
-- mirroring RealWorld app/password.lua (inlined, no separate module).
local function hash_password(password)
  local hash, err = security.pwhash_str(password)
  if not hash then error("pwhash_str failed: " .. tostring(err)) end
  return hash
end

local users = {
  { email = "alice@example.com", password_hash = hash_password("alice@example.com") },
  { email = "bob@example.com", password_hash = hash_password("bob@example.com") },
}

local function find_user(email)
  for _, user in ipairs(users) do
    if user.email == email then return user end
  end
  return nil
end

local function issue_token(email)
  local token, err = security.jwt.encode(
    { sub = email }, JWT_SECRET, { expires_in = JWT_EXPIRY })
  if not token then error("jwt.encode failed: " .. tostring(err)) end
  return token
end

-- Login: validate credentials, return a JWT.
router.route("POST", "/login", function(_, ctx)
  local ok, data = pcall(json.decode, ctx.body)
  if not ok or type(data) ~= "table" or type(data.user) ~= "table" then
    return { status = 400, body = { error = "expected a JSON body with a user object" } }
  end
  local email, password = data.user.email, data.user.password
  if type(email) ~= "string" or type(password) ~= "string" then
    return { status = 400, body = { error = "email and password are required" } }
  end
  local user = find_user(email)
  if not user or not security.pwhash_str_verify(password, user.password_hash) then
    return { status = 401, body = { error = "invalid credentials" } }
  end
  return { status = 200, body = { user = { email = user.email, token = issue_token(user.email) } } }
end)

-- Current user: require a valid Bearer token.
router.route("GET", "/me", function(_, ctx)
  local claims, kind = security.jwt.bearer(ctx.headers["authorization"], JWT_SECRET, { "Bearer" })
  if not claims then
    return { status = 401, body = { error = "unauthorized: " .. tostring(kind) } }
  end
  return { status = 200, body = { user = { email = claims.sub } } }
end)

local function handle_connection(client)
  local conn = http.new_connection(function()
    local data, data_err = socket.read(client)
    if not data then return nil, data_err end
    return data
  end)
  while true do
    local request, read_err, read_status = conn:next_request()
    if not request and not read_status then
      socket.close(client)
      return
    end
    if not request then
      socket.write(client, http.error_response(read_status or 400, { read_err }, nil, false))
      socket.close(client)
      return
    end
    local persistent = request.persistent_connection
      and (request.headers["connection"] or ""):lower() ~= "close"
    local ctx = http_context.new(request)
    router.handle(ctx)
    socket.write(client, http.response(ctx.status, ctx.res_headers,
                                       ctx.response_body(), nil, persistent))
    if not persistent then
      socket.close(client)
      return
    end
  end
end

local function self_test_request(method, path, body, token)
  local raw = method .. " " .. path .. " HTTP/1.1\r\n" ..
              "Host: lunet-demo\r\n" ..
              (token and ("Authorization: Bearer " .. token .. "\r\n") or "") ..
              (body and "Content-Type: application/json\r\n" or "") ..
              "Connection: close\r\n" ..
              (body and ("Content-Length: " .. #body .. "\r\n") or "") ..
              "\r\n" .. (body or "")
  local client = socket.connect("127.0.0.1", PORT)
  socket.write(client, raw)
  local response = ""
  while true do
    local part = socket.read(client)
    if not part then break end
    response = response .. part
  end
  socket.close(client)
  local status = tonumber(response:match("^HTTP/1%.1 (%d+)"))
  local body_text = response:match("\r\n\r\n(.*)$") or ""
  return status, body_text
end

lunet.spawn(function()
  local listener, listen_err = socket.listen("tcp", "127.0.0.1", PORT)
  if not listener then
    print("Failed to listen: " .. tostring(listen_err))
    os.exit(1)
  end
  print("=== lunet.security Demo: JWT auth, two static users ===")
  print("listening on http://127.0.0.1:" .. PORT .. " (loopback only)")
  print("users: alice@example.com / bob@example.com, password = the email")
  while true do
    local client, accept_err = socket.accept(listener)
    if not client then
      if accept_err then print("accept stopped: " .. tostring(accept_err)) end
      break
    end
    lunet.spawn(function() handle_connection(client) end)
  end
end)

-- Self-test, then keep serving for manual curl checks.
lunet.spawn(function()
  lunet.sleep(200)

  local login_ok, login_body = self_test_request("POST", "/login",
    '{"user":{"email":"alice@example.com","password":"alice@example.com"}}')
  local token = login_body:match('"token":"([^"]+)"')
  local login_bad, _ = self_test_request("POST", "/login",
    '{"user":{"email":"alice@example.com","password":"wrong"}}')
  local me_ok, me_body = self_test_request("GET", "/me", nil, token)
  local me_denied, _ = self_test_request("GET", "/me")

  assert(login_ok == 200, "login should be 200, got " .. tostring(login_ok))
  assert(token, "login response should carry a token")
  assert(login_bad == 401, "bad password should be 401, got " .. tostring(login_bad))
  assert(me_ok == 200, "/me with token should be 200, got " .. tostring(me_ok))
  assert(me_body:find('"email":"alice@example.com"', 1, true),
    "/me should return alice's email")
  assert(me_denied == 401, "/me without token should be 401, got " .. tostring(me_denied))

  print("self-test PASS: login 200, bad login 401, /me 200, /me unauthenticated 401")
  print("ready: curl -s -X POST localhost:" .. PORT
    .. "/login -H 'Content-Type: application/json' -d "
    .. "'{\"user\":{\"email\":\"alice@example.com\",\"password\":\"alice@example.com\"}}'")
  print("then: TOKEN=... ; curl -s localhost:" .. PORT .. "/me -H \"Authorization: Bearer $TOKEN\"")
end)
