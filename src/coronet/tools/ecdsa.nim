## ES256 (ECDSA over NIST P-256 / secp256r1) in pure Nim.
##
## Used for `POST /api/settings/apple/generate-client-secret` (Sign in with
## Apple client secrets) and available to library users for any ES256/JWS
## need. No C crypto, no new dependencies: nimcrypto provides SHA-256 and
## HMAC-SHA256 only; all field/scalar/point arithmetic is implemented here.
##
## * Field arithmetic mod p and scalar arithmetic mod n run on fixed-size
##   limbs (8 x uint32, uint64 intermediates) using Montgomery multiplication
##   (CIOS). No branches or memory indices depend on secret data.
## * Point arithmetic is Jacobian (dbl-2001-b / add-2007-bl / madd-2007-bl
##   from the EFD) with mask-based selection for the point at infinity, so
##   the secret scalar multiplication never branches on secret bits.
## * Secret scalars (the RFC 6979 nonce and `d` in `publicKey`) are
##   multiplied with a 4-bit fixed window over a constant table of G..15G,
##   selected with masks.
## * Inversions use Fermat's little theorem (fixed exponent p-2 / n-2).
## * `es256Sign` follows RFC 6979 section 3.2 (deterministic nonces) and
##   outputs the JWS ES256 signature format (r || s, 32 bytes each,
##   big-endian, no low-s normalisation).
##
## Error messages of `parseEcPrivateKeyPem` intentionally match golang-jwt v5
## for the cases PocketBase can hit through the Apple endpoint (PEM/base64
## failures, non-EC keys, other NIST curves), so the endpoint returns the
## same "Raw error:" texts as the reference server.

import std/[json, strutils]
import nimcrypto as nc
from security import base64UrlEncode

# ---------------------------------------------------------------------------
# Public types (required API)

type
  EcPrivateKey* = object
    ## A P-256 private key; `d` is the big-endian scalar, 1 <= d < n.
    d*: array[32, byte]

  EcPublicKey* = object
    ## A P-256 public key; big-endian affine coordinates.
    x*, y*: array[32, byte]

# ---------------------------------------------------------------------------
# Curve constants (P-256 / secp256r1)
#
# Fe is a fixed-size 256-bit integer: 8 little-endian uint32 limbs.
# All Fe values are kept canonically reduced (< modulus).

type Fe = array[8, uint32]

const
  P256 = Fe([0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0x00000000'u32,
             0x00000000'u32, 0x00000000'u32, 0x00000001'u32, 0xffffffff'u32])
  N256 = Fe([0xfc632551'u32, 0xf3b9cac2'u32, 0xa7179e84'u32, 0xbce6faad'u32,
             0xffffffff'u32, 0xffffffff'u32, 0x00000000'u32, 0xffffffff'u32])
  P256M0 = 0x00000001'u32   # -p^-1 mod 2^32
  N256M0 = 0xee00bc4f'u32   # -n^-1 mod 2^32
  P256R1 = Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32,
               0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])
  N256R1 = Fe([0x039cdaaf'u32, 0x0c46353d'u32, 0x58e8617b'u32, 0x43190552'u32,
               0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0x00000000'u32])
  P256R2 = Fe([0x00000003'u32, 0x00000000'u32, 0xffffffff'u32, 0xfffffffb'u32,
               0xfffffffe'u32, 0xffffffff'u32, 0xfffffffd'u32, 0x00000004'u32])
  N256R2 = Fe([0xbe79eea2'u32, 0x83244c95'u32, 0x49bd6fa6'u32, 0x4699799c'u32,
               0x2b6bec59'u32, 0x2845b239'u32, 0xf3d95620'u32, 0x66e12d94'u32])
  P256Minus2 = Fe([0xfffffffd'u32, 0xffffffff'u32, 0xffffffff'u32, 0x00000000'u32,
                   0x00000000'u32, 0x00000000'u32, 0x00000001'u32, 0xffffffff'u32])
  N256Minus2 = Fe([0xfc63254f'u32, 0xf3b9cac2'u32, 0xa7179e84'u32, 0xbce6faad'u32,
                   0xffffffff'u32, 0xffffffff'u32, 0x00000000'u32, 0xffffffff'u32])
  FeOne = Fe([1'u32, 0'u32, 0'u32, 0'u32, 0'u32, 0'u32, 0'u32, 0'u32])

# ---------------------------------------------------------------------------
# Limb helpers (branchless on secret data)

func isZeroU32(x: uint32): uint32 =
  ## 1'u32 if x == 0, else 0. Branchless.
  ((x or (0'u32 - x)) shr 31) xor 1'u32

func feIsZero(a: Fe): uint32 =
  var d: uint32 = 0
  for w in a.items:
    d = d or w
  isZeroU32(d)

func feEqual(a, b: Fe): bool =
  for i in 0 ..< 8:
    if a[i] != b[i]: return false
  true

func feCsel(mask: uint32, a, b: Fe): Fe =
  ## b xor (mask and (a xor b)): a when mask = 0xffffffff, b when 0.
  for i in 0 ..< 8:
    result[i] = b[i] xor (mask and (a[i] xor b[i]))

func feSubRaw(a, b: Fe): tuple[r: Fe, borrow: uint32] =
  ## a - b as a 256-bit subtraction; borrow is 1 if a < b.
  var borrow: uint32 = 0
  for i in 0 ..< 8:
    let t = uint64(a[i]) - uint64(b[i]) - uint64(borrow)
    result.r[i] = uint32(t and 0xffffffff'u64)
    borrow = uint32(t shr 63)
  result.borrow = borrow

func feGeqMask(a, b: Fe): uint32 =
  ## 1 if a >= b (as 256-bit little-endian integers), else 0.
  1'u32 - feSubRaw(a, b).borrow

func feAddMod(a, b, m: Fe): Fe =
  ## (a + b) mod m for a, b < m. One masked subtract; no secret branches.
  var carry: uint32 = 0
  for i in 0 ..< 8:
    let s = uint64(a[i]) + uint64(b[i]) + uint64(carry)
    result[i] = uint32(s and 0xffffffff'u64)
    carry = uint32(s shr 32)
  let ge = carry or feGeqMask(result, m)
  let mask = 0'u32 - ge
  result = feCsel(mask, feSubRaw(result, m).r, result)

func feAddRawMasked(r, m: Fe, mask: uint32): Fe =
  # r + m, applied only where mask is all-ones (helper for feSubMod).
  var carry: uint32 = 0
  for i in 0 ..< 8:
    let s = uint64(r[i]) + (uint64(m[i]) and uint64(mask)) + uint64(carry)
    result[i] = uint32(s and 0xffffffff'u64)
    carry = uint32(s shr 32)
  result

func feSubMod(a, b, m: Fe): Fe =
  ## (a - b) mod m for a, b < m. One masked add-back.
  let (r, borrow) = feSubRaw(a, b)
  let mask = 0'u32 - borrow
  feCsel(mask, feAddRawMasked(r, m, mask), r)

func shrFe(a: Fe, bits: int): Fe =
  ## Right shift of the 256-bit value by `bits` (0..255); only public shift
  ## amounts are used (window indices).
  if bits == 0:
    return a
  let limbShift = bits div 32
  let bitShift = bits mod 32
  for i in 0 ..< 8:
    let lo = if i + limbShift < 8: a[i + limbShift] else: 0'u32
    if bitShift == 0:
      result[i] = lo
    else:
      let hi = if i + limbShift + 1 < 8: a[i + limbShift + 1] else: 0'u32
      result[i] = (lo shr bitShift) or (hi shl (32 - bitShift))

# ---------------------------------------------------------------------------
# Montgomery multiplication (CIOS), 8 x 32-bit limbs

func montMul(a, b, m: Fe, m0: uint32): Fe =
  ## a * b * R^-1 mod m (R = 2^256). Requires a, b < m; result < m.
  ## t[8] is an exact 64-bit accumulator that may exceed 32 bits between
  ## iterations; the final value is < 2m so t[8] in {0, 1}.
  var t: array[9, uint64]
  for i in 0 ..< 8:
    # multiply step: t += a * b[i] (shifted one word up by construction)
    var c: uint64 = 0
    for j in 0 ..< 8:
      let cur = t[j] + uint64(a[j]) * uint64(b[i]) + c
      t[j] = cur and 0xffffffff'u64
      c = cur shr 32
    t[8] = t[8] + c
    # reduce step: t = (t + m * (m0 * t[0] mod 2^32)) / 2^32
    let mi = m0 * uint32(t[0])
    var cr: uint64 = 0
    block:
      let cur = t[0] + uint64(mi) * uint64(m[0])
      cr = cur shr 32
    for j in 1 ..< 8:
      let cur = t[j] + uint64(mi) * uint64(m[j]) + cr
      t[j - 1] = cur and 0xffffffff'u64
      cr = cur shr 32
    let cur8 = t[8] + cr
    t[7] = cur8 and 0xffffffff'u64
    t[8] = cur8 shr 32
  # final: v = t[8]*2^256 + t[0..7] < 2m; one conditional subtract of m.
  var r: Fe
  for i in 0 ..< 8:
    r[i] = uint32(t[i])
  let (r2, borrow) = feSubRaw(r, m)
  let t8nz = 1'u32 - isZeroU32(uint32(t[8]))
  # take r2 when t[8] != 0 (v >= 2^256 > m) or when no borrow (r >= m)
  let take = t8nz or (1'u32 - borrow)
  let mask = 0'u32 - take
  feCsel(mask, r2, r)

# ---------------------------------------------------------------------------
# Fixed-exponent exponentiation (Fermat inversion)

func montPow(base: Fe, e, m: Fe, m0: uint32, r1: Fe): Fe =
  ## base^e in Montgomery form; `e` is a public constant (p-2 / n-2), so the
  ## branch on its bits is not secret-dependent. `r1` is R mod m.
  result = r1
  var b = base
  for i in countdown(7, 0):
    for jbit in countdown(31, 0):
      let bit = (e[i] shr jbit) and 1'u32
      result = montMul(result, result, m, m0)
      if bit != 0:
        result = montMul(result, b, m, m0)

# ---------------------------------------------------------------------------
# Field (mod p) and scalar (mod n) wrappers
##
## Field values inside the point routines are held in Montgomery form.

func fpAdd(a, b: Fe): Fe = feAddMod(a, b, P256)
func fpSub(a, b: Fe): Fe = feSubMod(a, b, P256)
func fpMul(a, b: Fe): Fe = montMul(a, b, P256, P256M0)
func fpInv(a: Fe): Fe = montPow(a, P256Minus2, P256, P256M0, P256R1)
func toMontP(a: Fe): Fe = montMul(a, P256R2, P256, P256M0)
func fromMontP(a: Fe): Fe = montMul(a, FeOne, P256, P256M0)

func snAdd(a, b: Fe): Fe = feAddMod(a, b, N256)
func snMul(a, b: Fe): Fe = montMul(a, b, N256, N256M0)
func snInv(a: Fe): Fe = montPow(a, N256Minus2, N256, N256M0, N256R1)
func toMontN(a: Fe): Fe = montMul(a, N256R2, N256, N256M0)
func fromMontN(a: Fe): Fe = montMul(a, FeOne, N256, N256M0)

func reduceModN(a: Fe): Fe =
  ## a (< 2^256) reduced mod n with one masked subtract (2n > 2^256).
  let mask = 0'u32 - feGeqMask(a, N256)
  feCsel(mask, feSubRaw(a, N256).r, a)

# ---------------------------------------------------------------------------
# Big-endian byte conversions

func bytesToFe(b: openArray[byte]): Fe =
  doAssert b.len == 32
  for i in 0 ..< 8:
    var w: uint32 = 0
    for k in 0 ..< 4:
      w = (w shl 8) or uint32(b[28 - 4 * i + k])
    result[i] = w

func feToBytes32(a: Fe): array[32, byte] =
  for i in 0 ..< 8:
    let w = a[i]
    for k in 0 ..< 4:
      result[28 - 4 * i + k] = byte((w shr (8 * (3 - k))) and 0xff'u32)

# ---------------------------------------------------------------------------
# Jacobian point arithmetic (coordinates in Montgomery form)
#
# The point at infinity is (R mod p, R mod p, 0): Z == 0 marks it. Doubling
# preserves Z == 0; additions select the correct result with masks, so no
# branch ever depends on whether an intermediate point is the infinity.

type Jac = object
  x, y, z: Fe

const JacInf = Jac(x: P256R1, y: P256R1, z: Fe([0'u32, 0, 0, 0, 0, 0, 0, 0]))

const
  B256 = Fe([0x29c4bddf'u32, 0xd89cdf62'u32, 0x78843090'u32, 0xacf005cd'u32,
             0xf7212ed6'u32, 0xe5a220ab'u32, 0x04874834'u32, 0xdc30061d'u32])
    ## Montgomery form of the curve coefficient b.

# Generator window table (4-bit): iG in Montgomery form, Z = 1; the entry at
# index 0 is the point at infinity sentinel (Z = 0). Generated with the same
# arithmetic that the RFC 6979 test vectors validate.
const GWindowTable = [
  Jac(x: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32]),
      y: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32]),
      z: Fe([0x00000000'u32, 0x00000000'u32, 0x00000000'u32, 0x00000000'u32, 0x00000000'u32, 0x00000000'u32, 0x00000000'u32, 0x00000000'u32])),
  Jac(x: Fe([0x18a9143c'u32, 0x79e730d4'u32, 0x5fedb601'u32, 0x75ba95fc'u32, 0x77622510'u32, 0x79fb732b'u32, 0xa53755c6'u32, 0x18905f76'u32]),
      y: Fe([0xce95560a'u32, 0xddf25357'u32, 0xba19e45c'u32, 0x8b4ab8e4'u32, 0xdd21f325'u32, 0xd2e88688'u32, 0x25885d85'u32, 0x8571ff18'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x10ddd64d'u32, 0x850046d4'u32, 0xa433827d'u32, 0xaa6ae3c1'u32, 0x8d1490d9'u32, 0x73220503'u32, 0x3dcf3a3b'u32, 0xf6bb32e4'u32]),
      y: Fe([0x61bee1a5'u32, 0x2f3648d3'u32, 0xeb236ff8'u32, 0x152cd7cb'u32, 0x92042dbe'u32, 0x19a8fb0e'u32, 0x0a5b8a3b'u32, 0x78c57751'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x4eebc127'u32, 0xffac3f90'u32, 0x087d81fb'u32, 0xb027f84a'u32, 0x87cbbc98'u32, 0x66ad77dd'u32, 0xb6ff747e'u32, 0x26936a3f'u32]),
      y: Fe([0xc983a7eb'u32, 0xb04c5c1f'u32, 0x0861fe1a'u32, 0x583e47ad'u32, 0x1a2ee98e'u32, 0x78820831'u32, 0xe587cc07'u32, 0xd5f06a29'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x46918dcc'u32, 0x74b0b50d'u32, 0xc623c173'u32, 0x4650a6ed'u32, 0xe8100af2'u32, 0x0cdaacac'u32, 0x41b0176b'u32, 0x577362f5'u32]),
      y: Fe([0xe4cbaba6'u32, 0x2d96f24c'u32, 0xfad6f447'u32, 0x17628471'u32, 0xe5ddd22e'u32, 0x6b6c36de'u32, 0x4c5ab863'u32, 0x84b14c39'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0xc45c61f5'u32, 0xbe1b8aae'u32, 0x94b9537d'u32, 0x90ec649a'u32, 0xd076c20c'u32, 0x941cb5aa'u32, 0x890523c8'u32, 0xc9079605'u32]),
      y: Fe([0xe7ba4f10'u32, 0xeb309b4a'u32, 0xe5eb882b'u32, 0x73c568ef'u32, 0x7e7a1f68'u32, 0x3540a987'u32, 0x2dd1e916'u32, 0x73a076bb'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x3e77664a'u32, 0x40394737'u32, 0x346cee3e'u32, 0x55ae744f'u32, 0x5b17a3ad'u32, 0xd50a961a'u32, 0x54213673'u32, 0x13074b59'u32]),
      y: Fe([0xd377e44b'u32, 0x93d36220'u32, 0xadff14b5'u32, 0x299c2b53'u32, 0xef639f11'u32, 0xf424d44c'u32, 0x4a07f75f'u32, 0xa4c9916d'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0xa0173b4f'u32, 0x0746354e'u32, 0xd23c00f7'u32, 0x2bd20213'u32, 0x0c23bb08'u32, 0xf43eaab5'u32, 0xc3123e03'u32, 0x13ba5119'u32]),
      y: Fe([0x3f5b9d4d'u32, 0x2847d030'u32, 0x5da67bdd'u32, 0x6742f2f2'u32, 0x77c94195'u32, 0xef933bdc'u32, 0x6e240867'u32, 0xeaedd915'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x9499a78f'u32, 0x27f14cd1'u32, 0x6f9b3455'u32, 0x462ab5c5'u32, 0xf02cfc6b'u32, 0x8f90f02a'u32, 0xb265230d'u32, 0xb763891e'u32]),
      y: Fe([0x532d4977'u32, 0xf59da3a9'u32, 0xcf9eba15'u32, 0x21e3327d'u32, 0xbe60bbf0'u32, 0x123c7b84'u32, 0x7706df76'u32, 0x56ec12f2'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x264e20e8'u32, 0x75c96e8f'u32, 0x59a7a841'u32, 0xabe6bfed'u32, 0x44c8eb00'u32, 0x2cc09c04'u32, 0xf0c4e16b'u32, 0xe05b3080'u32]),
      y: Fe([0xa45f3314'u32, 0x1eb7777a'u32, 0xce5d45e3'u32, 0x56af7bed'u32, 0x88b12f1a'u32, 0x2b6e019a'u32, 0xfd835f9b'u32, 0x086659cd'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x9dc21ec8'u32, 0x2c18dbd1'u32, 0x0fcf8139'u32, 0x98f9868a'u32, 0x48250b49'u32, 0x737d2cd6'u32, 0x24b3428f'u32, 0xcc61c947'u32]),
      y: Fe([0x80dd9e76'u32, 0x0c2b4078'u32, 0x383fbe08'u32, 0xc43a8991'u32, 0x779be5d2'u32, 0x5f7d2d65'u32, 0xeb3b4ab5'u32, 0x78719a54'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x6245e404'u32, 0xea7d260a'u32, 0x6e7fdfe0'u32, 0x9de40795'u32, 0x8dac1ab5'u32, 0x1ff3a415'u32, 0x649c9073'u32, 0x3e7090f1'u32]),
      y: Fe([0x2b944e88'u32, 0x1a768561'u32, 0xe57f61c8'u32, 0x250f939e'u32, 0x1ead643d'u32, 0x0c0daa89'u32, 0xe125b88e'u32, 0x68930023'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0xd2697768'u32, 0x04b71aa7'u32, 0xca345a33'u32, 0xabdedef5'u32, 0xee37385e'u32, 0x2409d29d'u32, 0xcb83e156'u32, 0x4ee1df77'u32]),
      y: Fe([0x1cbb5b43'u32, 0x0cac12d9'u32, 0xca895637'u32, 0x170ed2f6'u32, 0x8ade6d66'u32, 0x28228cfa'u32, 0x53238aca'u32, 0x7ff57c95'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0x4b2ed709'u32, 0xccc42563'u32, 0x856fd30d'u32, 0x0e356769'u32, 0x559e9811'u32, 0xbcbcd43f'u32, 0x5395b759'u32, 0x738477ac'u32]),
      y: Fe([0xc00ee17f'u32, 0x35752b90'u32, 0x742ed2e3'u32, 0x68748390'u32, 0xbd1f5bc1'u32, 0x7cd06422'u32, 0xc9e7b797'u32, 0xfbc08769'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0xb0cf664a'u32, 0xa242a35b'u32, 0x7f9707e3'u32, 0x126e48f7'u32, 0xc6832660'u32, 0x1717bf54'u32, 0xfd12c72e'u32, 0xfaae7332'u32]),
      y: Fe([0x995d586b'u32, 0x27b52db7'u32, 0x832237c2'u32, 0xbe29569e'u32, 0x2a65e7db'u32, 0xe8e4193e'u32, 0x2eaa1bbb'u32, 0x152706dc'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32])),
  Jac(x: Fe([0xbc60055b'u32, 0x72bcd8b7'u32, 0x56e27e4b'u32, 0x03cc23ee'u32, 0xe4819370'u32, 0xee337424'u32, 0x0ad3da09'u32, 0xe2aa0e43'u32]),
      y: Fe([0x6383c45d'u32, 0x40b8524f'u32, 0x42a41b25'u32, 0xd7663554'u32, 0x778a4797'u32, 0x64efa6de'u32, 0x7079adf4'u32, 0x2042170a'u32]),
      z: Fe([0x00000001'u32, 0x00000000'u32, 0x00000000'u32, 0xffffffff'u32, 0xffffffff'u32, 0xffffffff'u32, 0xfffffffe'u32, 0x00000000'u32]))
]

func jacCsel(mask: uint32, a, b: Jac): Jac =
  result.x = feCsel(mask, a.x, b.x)
  result.y = feCsel(mask, a.y, b.y)
  result.z = feCsel(mask, a.z, b.z)

func pointDouble(pt: Jac): Jac =
  ## dbl-2001-b (Jacobian, a = -3). Keeps Z == 0 for the point at infinity.
  let delta = fpMul(pt.z, pt.z)
  let gamma = fpMul(pt.y, pt.y)
  let beta = fpMul(pt.x, gamma)
  # alpha = 3*(x - delta)*(x + delta) with delta = z^2 (a = -3 shortcut)
  let t = fpMul(fpSub(pt.x, delta), fpAdd(pt.x, delta))
  let alpha = fpAdd(fpAdd(t, t), t)
  let beta4 = fpAdd(fpAdd(beta, beta), fpAdd(beta, beta))
  let beta8 = fpAdd(beta4, beta4)
  let gamma2 = fpMul(gamma, gamma)
  let gamma4 = fpAdd(fpAdd(gamma2, gamma2), fpAdd(gamma2, gamma2))
  let gamma8 = fpAdd(gamma4, gamma4)
  let x3 = fpSub(fpMul(alpha, alpha), beta8)
  let z3 = fpSub(fpSub(fpMul(fpAdd(pt.y, pt.z), fpAdd(pt.y, pt.z)), gamma), delta)
  let y3 = fpSub(fpMul(alpha, fpSub(beta4, x3)), gamma8)
  Jac(x: x3, y: y3, z: z3)

func pointAddMixedSafe(r, t: Jac): Jac =
  ## r (Jacobian) + t (affine as Jacobian with z = 1, or infinity z = 0),
  ## constant-time: the formula result is computed unconditionally and then
  ## selected with masks, so neither the table index nor r's infinitude
  ## leaks. madd-2007-bl (Z2 = 1).
  let zz = fpMul(r.z, r.z)
  let u2 = fpMul(t.x, zz)
  let s2 = fpMul(fpMul(t.y, r.z), zz)
  let h = fpSub(u2, r.x)
  let hh = fpMul(h, h)
  let hh2 = fpAdd(hh, hh)
  let i4 = fpAdd(hh2, hh2)
  let j = fpMul(h, i4)
  let r2 = fpAdd(fpSub(s2, r.y), fpSub(s2, r.y))
  let v = fpMul(r.x, i4)
  let x3 = fpSub(fpSub(fpMul(r2, r2), j), fpAdd(v, v))
  let y3 = fpSub(fpMul(r2, fpSub(v, x3)), fpAdd(fpMul(r.y, j), fpMul(r.y, j)))
  let z3 = fpSub(fpSub(fpMul(fpAdd(r.z, h), fpAdd(r.z, h)), zz), hh)
  result = Jac(x: x3, y: y3, z: z3)
  let rIsInf = feIsZero(r.z)
  let tIsInf = feIsZero(t.z)
  result = jacCsel(0'u32 - rIsInf, t, result)
  result = jacCsel(0'u32 - tIsInf, r, result)

func pointAddFull(a, b: Jac): Jac =
  ## add-2007-bl (both Jacobian). Used only with public points, so plain
  ## branches on infinity / equality are fine here.
  if feIsZero(a.z) == 1: return b
  if feIsZero(b.z) == 1: return a
  let z1z1 = fpMul(a.z, a.z)
  let z2z2 = fpMul(b.z, b.z)
  let u1 = fpMul(a.x, z2z2)
  let u2 = fpMul(b.x, z1z1)
  let s1 = fpMul(fpMul(a.y, b.z), z2z2)
  let s2 = fpMul(fpMul(b.y, a.z), z1z1)
  let h = fpSub(u2, u1)
  let sDiff = fpSub(s2, s1)
  let rr = fpAdd(sDiff, sDiff)   # r = 2*(S2 - S1)
  if feIsZero(h) == 1:
    if feIsZero(rr) == 1:
      return pointDouble(a)
    return JacInf
  let h2 = fpAdd(h, h)
  let i = fpMul(h2, h2)
  let j = fpMul(h, i)
  let v = fpMul(u1, i)
  let x3 = fpSub(fpSub(fpMul(rr, rr), j), fpAdd(v, v))
  let y3 = fpSub(fpMul(rr, fpSub(v, x3)), fpAdd(fpMul(s1, j), fpMul(s1, j)))
  let z3 = fpMul(fpSub(fpSub(fpMul(fpAdd(a.z, b.z), fpAdd(a.z, b.z)), z1z1), z2z2), h)
  Jac(x: x3, y: y3, z: z3)

func jacToAffine(pt: Jac): tuple[x, y: Fe] =
  ## Requires pt != infinity. One Fermat inversion.
  let zInv = fpInv(pt.z)
  let zInv2 = fpMul(zInv, zInv)
  result.x = fpMul(pt.x, zInv2)
  result.y = fpMul(fpMul(pt.y, zInv2), zInv)

func tableSelect(nib: uint32): Jac =
  ## Constant-time selection from GWindowTable; nib in [0, 15] is secret.
  for i in 0 ..< 16:
    let eqMask = 0'u32 - isZeroU32(nib xor uint32(i))
    for j in 0 ..< 8:
      result.x[j] = result.x[j] or (GWindowTable[i].x[j] and eqMask)
      result.y[j] = result.y[j] or (GWindowTable[i].y[j] and eqMask)
      result.z[j] = result.z[j] or (GWindowTable[i].z[j] and eqMask)

func scalarMultG(scalar: Fe): Jac =
  ## scalar * G for a secret scalar (plain limbs, any 256-bit value; the
  ## caller reduces mod n first). 4-bit fixed window, masked table lookup.
  var acc = JacInf
  for wi in 0 ..< 64:
    if wi > 0:
      acc = pointDouble(pointDouble(pointDouble(pointDouble(acc))))
    let nib = (shrFe(scalar, 4 * (63 - wi))[0]) and 0xf'u32
    acc = pointAddMixedSafe(acc, tableSelect(nib))
  acc

func scalarMultGeneric(scalar: Fe, pt: Jac): Jac =
  ## scalar * pt via double-and-add for public scalars/points (verify path).
  var acc = JacInf
  for i in countdown(7, 0):
    for jbit in countdown(31, 0):
      acc = pointDouble(acc)
      if ((scalar[i] shr jbit) and 1'u32) != 0:
        acc = pointAddFull(acc, pt)
  acc

# ---------------------------------------------------------------------------
# SHA-256 / HMAC-SHA256 helpers

proc hmac32(key, data: openArray[byte]): array[32, byte] =
  let d = nc.sha256.hmac(key, data)
  d.data

proc sha256Bytes(data: openArray[byte]): array[32, byte] =
  let d = nc.sha256.digest(data)
  d.data

proc toBytes(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i in 0 ..< s.len:
    result[i] = byte(s[i])

# ---------------------------------------------------------------------------
# RFC 6979 deterministic nonces (section 3.2, hlen = qlen = 256)

type Rfc6979State = object
  k: array[32, byte]   # HMAC key
  v: array[32, byte]   # running value

proc rfc6979Init(dOctets, hModNOctets: array[32, byte]): Rfc6979State =
  ## dOctets = int2octets(x), hModNOctets = bits2octets(H(m)) for qlen 256.
  var k, v: array[32, byte]
  for i in 0 ..< 32:
    v[i] = 0x01'u8
    k[i] = 0x00'u8
  var data: seq[byte] = @[]
  data.add v
  data.add 0x00'u8
  data.add dOctets
  data.add hModNOctets
  k = hmac32(k, data)
  v = hmac32(k, v)
  data.setLen(0)
  data.add v
  data.add 0x01'u8
  data.add dOctets
  data.add hModNOctets
  k = hmac32(k, data)
  v = hmac32(k, v)
  result = Rfc6979State(k: k, v: v)

proc rfc6979Next(st: var Rfc6979State): Fe =
  ## Returns the next candidate nonce k as plain limbs (NOT reduced: the
  ## RFC rejects candidates outside [1, n-1] rather than reducing them).
  ## If k is invalid the state is rekeyed and an all-zero Fe is returned.
  st.v = hmac32(st.k, st.v)
  result = bytesToFe(st.v)
  let bad = feIsZero(result) or feGeqMask(result, N256)
  if bad != 0'u32:
    var data: seq[byte] = @[]
    data.add st.v
    data.add 0x00'u8
    st.k = hmac32(st.k, data)
    st.v = hmac32(st.k, st.v)
    result = Fe([0'u32, 0, 0, 0, 0, 0, 0, 0])

proc rfc6979Rekey(st: var Rfc6979State) =
  var data: seq[byte] = @[]
  data.add st.v
  data.add 0x00'u8
  st.k = hmac32(st.k, data)
  st.v = hmac32(st.k, st.v)

# ---------------------------------------------------------------------------
# Public key derivation

proc publicKey*(key: EcPrivateKey): EcPublicKey =
  ## d * G as affine coordinates. Raises ValueError if d mod n == 0.
  let d = reduceModN(bytesToFe(key.d))
  if feIsZero(d) == 1:
    raise newException(ValueError, "invalid EC private key: d is not in [1, n-1]")
  let pt = jacToAffine(scalarMultG(d))
  result.x = feToBytes32(fromMontP(pt.x))
  result.y = feToBytes32(fromMontP(pt.y))

# ---------------------------------------------------------------------------
# ES256 signing

proc es256SignCompute(key: EcPrivateKey, message: openArray[byte]): tuple[r, s: Fe] =
  let h = sha256Bytes(message)
  # bits2int for qlen = 256 keeps all bits; ECDSA then works mod n.
  let z = reduceModN(bytesToFe(h))
  let d = reduceModN(bytesToFe(key.d))
  if feIsZero(d) == 1:
    raise newException(ValueError, "invalid EC private key: d is not in [1, n-1]")
  let dMont = toMontN(d)
  let zMont = toMontN(z)
  # RFC 6979 inputs: int2octets(x) = d (already < n), bits2octets(H(m)) = z.
  var st = rfc6979Init(feToBytes32(d), feToBytes32(z))
  while true:
    var k = rfc6979Next(st)
    if feIsZero(k) == 1:
      continue   # out-of-range candidate; the state was already rekeyed
    let pt = jacToAffine(scalarMultG(k))
    let xPlain = fromMontP(pt.x)
    let r = reduceModN(xPlain)
    let kMont = toMontN(k)
    let kInv = snInv(kMont)
    let rd = snMul(toMontN(r), dMont)
    let s = fromMontN(snMul(kInv, snAdd(zMont, rd)))
    if feIsZero(r) != 1 and feIsZero(s) != 1:
      result = (r, s)
      zeroMem(addr k[0], sizeof(k))
      zeroMem(addr st.k[0], sizeof(st.k))
      zeroMem(addr st.v[0], sizeof(st.v))
      break
    # r == 0 or s == 0 (~2^-256): draw a fresh nonce
    rfc6979Rekey(st)

proc es256Sign*(key: EcPrivateKey, message: openArray[byte]): array[64, byte] =
  ## ECDSA over SHA-256(message) with a deterministic RFC 6979 nonce.
  ## Returns r || s, each 32 bytes big-endian (JWS ES256 format).
  let (r, s) = es256SignCompute(key, message)
  let rb = feToBytes32(r)
  let sb = feToBytes32(s)
  for i in 0 ..< 32:
    result[i] = rb[i]
    result[32 + i] = sb[i]

proc es256Sign*(key: EcPrivateKey, message: string): array[64, byte] =
  es256Sign(key, toBytes(message))

# ---------------------------------------------------------------------------
# ES256 verification

proc es256Verify*(pub: EcPublicKey, message: openArray[byte],
                  sig: array[64, byte]): bool =
  ## Standard ECDSA verification; rejects r or s outside [1, n-1].
  let rFe = bytesToFe(sig.toOpenArray(0, 31))
  let sFe = bytesToFe(sig.toOpenArray(32, 63))
  if feIsZero(rFe) == 1 or feIsZero(sFe) == 1: return false
  if feGeqMask(rFe, N256) == 1'u32: return false
  if feGeqMask(sFe, N256) == 1'u32: return false
  # public key must be a valid curve point
  let x = bytesToFe(pub.x)
  let y = bytesToFe(pub.y)
  if feGeqMask(x, P256) == 1'u32 or feGeqMask(y, P256) == 1'u32:
    return false
  let xM = toMontP(x)
  let yM = toMontP(y)
  let y2 = fpMul(yM, yM)
  let x3 = fpMul(fpMul(xM, xM), xM)
  let x3m3x = fpSub(x3, fpAdd(fpAdd(xM, xM), xM))
  if not feEqual(y2, fpAdd(x3m3x, B256)):
    return false
  let z = reduceModN(bytesToFe(sha256Bytes(message)))
  # w = s^-1, u1 = z*w, u2 = r*w (all mod n)
  let sMont = toMontN(sFe)
  let w = snInv(sMont)
  let u1 = fromMontN(snMul(toMontN(z), w))
  let u2 = fromMontN(snMul(toMontN(rFe), w))
  let q = Jac(x: xM, y: yM, z: toMontP(FeOne))
  let pt = pointAddFull(scalarMultG(u1), scalarMultGeneric(u2, q))
  if feIsZero(pt.z) == 1:
    return false
  let (ax, _) = jacToAffine(pt)
  let xModN = reduceModN(fromMontP(ax))
  feEqual(xModN, rFe)

proc es256Verify*(pub: EcPublicKey, message: string,
                  sig: array[64, byte]): bool =
  es256Verify(pub, toBytes(message), sig)

# ---------------------------------------------------------------------------
# JWT / JWS with ES256

proc signJwtES256*(header, claims: JsonNode, key: EcPrivateKey): string =
  ## Signs a JWT with ES256: base64url(header) "." base64url(claims) "."
  ## base64url(signature), all segments without padding. `header` and
  ## `claims` are serialised with std/json, which preserves key order.
  if header.isNil or header.kind != JObject:
    raise newException(ValueError, "JWT header must be a JSON object")
  if claims.isNil or claims.kind != JObject:
    raise newException(ValueError, "JWT claims must be a JSON object")
  let headerSeg = base64UrlEncode($header)
  let payloadSeg = base64UrlEncode($claims)
  let sig = es256Sign(key, headerSeg & "." & payloadSeg)
  var sigStr = newString(64)
  for i in 0 ..< 64:
    sigStr[i] = char(sig[i])
  result = headerSeg & "." & payloadSeg & "." & base64UrlEncode(sigStr)

# ---------------------------------------------------------------------------
# Minimal strict DER reader

type Der = object
  buf: seq[byte]
  pos: int

proc derAt(d: Der, i: int): byte =
  if i >= d.buf.len:
    raise newException(ValueError, "malformed DER: unexpected end of data")
  d.buf[i]

proc derReadHeader(d: var Der, expectedTag: uint8): int =
  ## Reads a TLV header with the given tag, returns the content length and
  ## leaves `pos` at the content start. Definite lengths only.
  let tag = derAt(d, d.pos)
  inc d.pos
  if tag != expectedTag:
    raise newException(ValueError,
      "malformed DER: expected tag 0x" & toHex(BiggestInt(expectedTag)) &
      " but found 0x" & toHex(BiggestInt(tag)))
  let l1 = derAt(d, d.pos)
  inc d.pos
  var contentLen: int
  if l1 < 0x80'u8:
    contentLen = int(l1)
  elif l1 == 0x80'u8:
    raise newException(ValueError, "malformed DER: indefinite length")
  else:
    let n = int(l1) - 0x80
    if n > 4:
      raise newException(ValueError, "malformed DER: length of length > 4")
    contentLen = 0
    for _ in 1 ..< n + 1:
      contentLen = (contentLen shl 8) or int(derAt(d, d.pos))
      inc d.pos
  if d.pos + contentLen > d.buf.len:
    raise newException(ValueError, "malformed DER: content exceeds buffer")
  result = contentLen

proc derReadInt(d: var Der, maxVal: int): int =
  ## Reads a small non-negative INTEGER (max 4 bytes, minimal encoding).
  let n = derReadHeader(d, 0x02'u8)
  if n == 0 or n > 4:
    raise newException(ValueError, "malformed DER: unsupported INTEGER size")
  var v: int = 0
  let first = derAt(d, d.pos)
  if first == 0 and n > 1 and (int(derAt(d, d.pos + 1)) and 0x80) == 0:
    raise newException(ValueError, "malformed DER: non-minimal INTEGER")
  if (int(first) and 0x80) != 0:
    raise newException(ValueError, "malformed DER: negative INTEGER")
  for i in 0 ..< n:
    v = (v shl 8) or int(derAt(d, d.pos + i))
  inc d.pos, n
  if v > maxVal:
    raise newException(ValueError, "malformed DER: INTEGER value out of range")
  result = v

proc derReadContent(d: var Der, tag: uint8): seq[byte] =
  ## Reads any TLV and returns its content bytes.
  let n = derReadHeader(d, tag)
  result = d.buf[d.pos ..< d.pos + n]
  inc d.pos, n

proc derPeekTag(d: Der): uint8 =
  if d.pos >= d.buf.len:
    return 0'u8
  d.buf[d.pos]

proc derSkip(d: var Der, n: int) =
  if d.pos + n > d.buf.len:
    raise newException(ValueError, "malformed DER: unexpected end of data")
  inc d.pos, n

# ---------------------------------------------------------------------------
# SEC1 / PKCS#8 private key parsing

const
  OidEcPublicKey = [0x2a'u8, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01]      # 1.2.840.10045.2.1
  OidPrime256v1 = [0x2a'u8, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07] # 1.2.840.10045.3.1.7
  OidRsaEncryption = [0x2a'u8, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]
  OidSecp384r1 = [0x2b'u8, 0x81, 0x04, 0x00, 0x22]                    # 1.3.132.0.34
  OidSecp521r1 = [0x2b'u8, 0x81, 0x04, 0x00, 0x23]                    # 1.3.132.0.35

proc checkCurveOid(oid: seq[byte]) =
  ## Raises the golang-jwt v5 error text for known non-P-256 curves so the
  ## Apple endpoint returns the reference server's message, and a clear
  ## ValueError for anything unknown.
  if oid == @OidPrime256v1:
    return
  if oid == @OidSecp384r1 or oid == @OidSecp521r1:
    raise newException(ValueError, "key is invalid.")
  raise newException(ValueError, "unknown elliptic curve")

proc parseSec1EcPrivateKey(der: seq[byte], requireCurve: bool): array[32, byte] =
  ## RFC 5915 ECPrivateKey (P-256 only). Returns d.
  var d = Der(buf: der, pos: 0)
  let seqLen = derReadHeader(d, 0x30'u8)
  let seqEnd = d.pos + seqLen
  if seqEnd != d.buf.len:
    raise newException(ValueError, "malformed DER: trailing data")
  let version = derReadInt(d, 1)
  if version != 1:
    raise newException(ValueError, "invalid EC private key version")
  var dBytes = derReadContent(d, 0x04'u8)
  if dBytes.len != 32:
    raise newException(ValueError, "invalid EC private key length")
  var sawCurve = false
  while d.pos < seqEnd:
    let tag = derPeekTag(d)
    if tag == 0xa0'u8:
      if sawCurve:
        raise newException(ValueError, "malformed DER: duplicate curve parameters")
      let paramsLen = derReadHeader(d, 0xa0'u8)
      let paramsEnd = d.pos + paramsLen
      if paramsEnd > seqEnd:
        raise newException(ValueError, "malformed DER: content exceeds structure")
      checkCurveOid(derReadContent(d, 0x06'u8))
      if d.pos != paramsEnd:
        raise newException(ValueError, "malformed DER: invalid curve parameters")
      sawCurve = true
    elif tag == 0xa1'u8:
      let pubLen = derReadHeader(d, 0xa1'u8)
      if d.pos + pubLen > seqEnd:
        raise newException(ValueError, "malformed DER: content exceeds structure")
      derSkip(d, pubLen)   # optional embedded public key; not needed
    else:
      raise newException(ValueError, "malformed DER: unexpected EC private key element")
  if requireCurve and not sawCurve:
    raise newException(ValueError, "EC private key is missing the named curve parameters")
  # validate the scalar range
  let dFe = bytesToFe(dBytes)
  if feIsZero(dFe) == 1 or feGeqMask(dFe, N256) == 1'u32:
    raise newException(ValueError, "invalid EC private key: d is not in [1, n-1]")
  for i in 0 ..< 32:
    result[i] = dBytes[i]

proc parsePkcs8PrivateKey(der: seq[byte]): array[32, byte] =
  ## PKCS#8 PrivateKeyInfo carrying an EC P-256 key (the Apple .p8 format).
  var d = Der(buf: der, pos: 0)
  let seqLen = derReadHeader(d, 0x30'u8)
  let seqEnd = d.pos + seqLen
  if seqEnd != d.buf.len:
    raise newException(ValueError, "malformed DER: trailing data")
  let version = derReadInt(d, 1)
  if version != 0:
    raise newException(ValueError, "unsupported PKCS#8 version")
  # AlgorithmIdentifier
  let algLen = derReadHeader(d, 0x30'u8)
  let algEnd = d.pos + algLen
  if algEnd > seqEnd:
    raise newException(ValueError, "malformed DER: content exceeds structure")
  let algOid = derReadContent(d, 0x06'u8)
  if algOid != @OidEcPublicKey:
    # golang-jwt v5 reports the type-assert failure for anything that
    # x509 parses as a non-EC key (RSA, Ed25519, ...).
    raise newException(ValueError, "key is not a valid ECDSA private key.")
  checkCurveOid(derReadContent(d, 0x06'u8))
  if d.pos != algEnd:
    raise newException(ValueError, "malformed DER: invalid algorithm identifier")
  # OCTET STRING wrapping the SEC1 ECPrivateKey
  let innerLen = derReadHeader(d, 0x04'u8)
  if d.pos + innerLen > seqEnd:
    raise newException(ValueError, "malformed DER: content exceeds structure")
  let inner = d.buf[d.pos ..< d.pos + innerLen]
  inc d.pos, innerLen
  if d.pos != seqEnd:
    raise newException(ValueError, "malformed DER: trailing data in PrivateKeyInfo")
  parseSec1EcPrivateKey(inner, requireCurve = false)

# ---------------------------------------------------------------------------
# PEM parsing

const
  PemLabelPkcs8 = "-----BEGIN PRIVATE KEY-----"
  PemLabelSec1 = "-----BEGIN EC PRIVATE KEY-----"
  ErrNotPem = "invalid key: Key must be a PEM encoded PKCS1 or PKCS8 key."

proc pemBase64Decode(body: string): seq[byte] =
  ## Strict base64 for the PEM body: only alphabet characters, CR/LF and
  ## spaces between them, canonical padding, multiple of 4.
  var chars = newStringOfCap(body.len)
  for c in body:
    if c in {'\r', '\n', ' ', '\t'}:
      continue
    if c notin {'A'..'Z', 'a'..'z', '0'..'9', '+', '/', '='}:
      raise newException(ValueError, ErrNotPem)
    chars.add c
  if chars.len == 0 or chars.len mod 4 != 0:
    raise newException(ValueError, ErrNotPem)
  let dataLen = chars.len - int(chars[^1] == '=') - int(chars[^2] == '=')
  # at most 2 padding chars, only at the end
  if dataLen < chars.len - 2:
    raise newException(ValueError, ErrNotPem)
  if '=' in chars[0 ..< dataLen]:
    raise newException(ValueError, ErrNotPem)
  const Table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  result = newSeq[byte](chars.len div 4 * 3)
  var outIdx = 0
  var i = 0
  while i < chars.len:
    var v: uint32 = 0
    for j in 0 ..< 4:
      let c = chars[i + j]
      if c == '=':
        v = v shl 6
      else:
        let ix = Table.find(c)
        if ix < 0:
          raise newException(ValueError, ErrNotPem)
        v = (v shl 6) or uint32(ix)
    result[outIdx] = byte((v shr 16) and 0xff'u32)
    result[outIdx + 1] = byte((v shr 8) and 0xff'u32)
    result[outIdx + 2] = byte(v and 0xff'u32)
    outIdx += 3
    i += 4
  let pad = chars.len - dataLen
  if pad > 0:
    result.setLen(result.len - pad)

proc parseEcPrivateKeyPem*(pem: string): EcPrivateKey =
  ## Parses an ECDSA P-256 private key from PEM: either PKCS#8
  ## "-----BEGIN PRIVATE KEY-----" (the Apple .p8 format) or SEC1
  ## "-----BEGIN EC PRIVATE KEY-----". Leading/trailing whitespace, blank
  ## lines and CRLF endings are allowed; any leading non-PEM text is
  ## skipped, like Go's pem.Decode.
  ##
  ## Raises ValueError (message matching golang-jwt v5 where the Apple
  ## endpoint can hit it) for: bad PEM/base64, malformed DER, non-EC keys
  ## (e.g. RSA), other curves (e.g. P-384) and d out of range.
  let lines = pem.splitLines()
  var idx = 0
  var label = ""
  # scan for the first BEGIN line
  while idx < lines.len:
    let t = lines[idx].strip()
    if t == PemLabelPkcs8 or t == PemLabelSec1:
      label = t
      inc idx
      break
    inc idx
  if label.len == 0:
    raise newException(ValueError, ErrNotPem)
  let endLabel = if label == PemLabelPkcs8: "-----END PRIVATE KEY-----"
                 else: "-----END EC PRIVATE KEY-----"
  var body = ""
  var foundEnd = false
  while idx < lines.len:
    let t = lines[idx].strip()
    inc idx
    if t == endLabel:
      foundEnd = true
      break
    body.add t
  if not foundEnd:
    raise newException(ValueError, ErrNotPem)
  let der = pemBase64Decode(body)
  var dBytes: array[32, byte]
  if label == PemLabelPkcs8:
    dBytes = parsePkcs8PrivateKey(der)
  else:
    dBytes = parseSec1EcPrivateKey(der, requireCurve = true)
  result = EcPrivateKey(d: dBytes)
