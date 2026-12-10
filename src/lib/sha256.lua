-- Pure-Lua SHA-256 and HMAC-SHA256 for CC:Tweaked (Cobalt, bit32).
-- API:
--   sha256.digest(str)        -> 32-byte binary string
--   sha256.hex(str)           -> 64-char lowercase hex
--   sha256.hmacKey(secret)    -> precomputed key (saves 2 compressions per MAC)
--   sha256.hmac(key, str)     -> 64-char hex MAC (key from hmacKey)
--   sha256.selftest()         -> true or false, msg

local band, bnot, bxor = bit32.band, bit32.bnot, bit32.bxor
local rrotate, rshift = bit32.rrotate, bit32.rshift
local byte, char, format, rep, floor = string.byte, string.char, string.format, string.rep, math.floor

local MOD = 4294967296

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local IV = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }

local W = {} -- reused message schedule

-- Process one 64-byte block of s starting at index i into state H (in place).
local function compress(H, s, i)
  for j = 1, 16 do
    local a, b, c, d = byte(s, i, i + 3)
    W[j] = ((a * 256 + b) * 256 + c) * 256 + d
    i = i + 4
  end
  for j = 17, 64 do
    local w15, w2 = W[j - 15], W[j - 2]
    local s0 = bxor(rrotate(w15, 7), rrotate(w15, 18), rshift(w15, 3))
    local s1 = bxor(rrotate(w2, 17), rrotate(w2, 19), rshift(w2, 10))
    W[j] = (W[j - 16] + s0 + W[j - 7] + s1) % MOD
  end
  local a, b, c, d, e, f, g, h = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
  for j = 1, 64 do
    local S1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
    local ch = bxor(band(e, f), band(bnot(e), g))
    local t1 = h + S1 + ch + K[j] + W[j]
    local S0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
    local maj = bxor(band(a, b), band(a, c), band(b, c))
    h, g, f = g, f, e
    e = (d + t1) % MOD
    d, c, b = c, b, a
    a = (t1 + S0 + maj) % MOD
  end
  H[1] = (H[1] + a) % MOD; H[2] = (H[2] + b) % MOD
  H[3] = (H[3] + c) % MOD; H[4] = (H[4] + d) % MOD
  H[5] = (H[5] + e) % MOD; H[6] = (H[6] + f) % MOD
  H[7] = (H[7] + g) % MOD; H[8] = (H[8] + h) % MOD
end

local function u32be(x)
  return char(floor(x / 16777216) % 256, floor(x / 65536) % 256, floor(x / 256) % 256, x % 256)
end

local function copy(t) return { t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8] } end

-- Finish hashing `msg`, continuing from state H that has already absorbed `prefixLen` bytes.
local function finish(H, msg, prefixLen)
  local n = #msg
  local full = n - n % 64
  for i = 1, full, 64 do compress(H, msg, i) end
  local tail = msg:sub(full + 1) .. "\128"
  tail = tail .. rep("\0", (56 - #tail % 64) % 64)
  local bits = (prefixLen + n) * 8
  tail = tail .. u32be(floor(bits / MOD)) .. u32be(bits % MOD)
  for i = 1, #tail, 64 do compress(H, tail, i) end
  return H
end

local function toBin(H)
  local out = {}
  for i = 1, 8 do out[i] = u32be(H[i]) end
  return table.concat(out)
end

local function toHex(H)
  return format("%08x%08x%08x%08x%08x%08x%08x%08x", H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8])
end

local M = {}

function M.digest(s) return toBin(finish(copy(IV), s, 0)) end
function M.hex(s) return toHex(finish(copy(IV), s, 0)) end

function M.hmacKey(secret)
  local key = secret
  if #key > 64 then key = M.digest(key) end
  key = key .. rep("\0", 64 - #key)
  local ip, op = {}, {}
  for i = 1, 64 do
    local b = byte(key, i)
    ip[i] = char(bxor(b, 0x36))
    op[i] = char(bxor(b, 0x5c))
  end
  local hi, ho = copy(IV), copy(IV)
  compress(hi, table.concat(ip), 1)
  compress(ho, table.concat(op), 1)
  return { i = hi, o = ho }
end

function M.hmac(k, msg)
  local inner = toBin(finish(copy(k.i), msg, 64))
  return toHex(finish(copy(k.o), inner, 64))
end

function M.selftest()
  local cases = {
    { M.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" },
    { M.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
    { M.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1" },
    { M.hmac(M.hmacKey("Jefe"), "what do ya want for nothing?"),
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843" },
  }
  for i, c in ipairs(cases) do
    if c[1] ~= c[2] then return false, "case " .. i .. " got " .. c[1] end
  end
  return true
end

return M
