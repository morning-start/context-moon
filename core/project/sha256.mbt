///|
fn rotr32(x : UInt32, n : Int32) -> UInt32 {
  (x >> n) | (x << (32 - n))
}

///|
// K constants for SHA-256 (FIPS 180-4).
let sha256_k : FixedArray[UInt32] = [
  0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U, 0x923f82a4U,
  0xab1c5ed5U, 0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU,
  0x9bdc06a7U, 0xc19bf174U, 0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU,
  0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU, 0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U,
  0xc6e00bf3U, 0xd5a79147U, 0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU,
  0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U, 0xa2bfe8a1U, 0xa81a664bU,
  0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U, 0x19a4c116U,
  0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU, 0x682e6ff3U,
  0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U, 0x90befffaU, 0xa4506cebU, 0xbef9a3f7U,
  0xc67178f2U,
]

///|
// Byte `i` of the SHA-256 padded message for `data` (length `n`, padded total
// `total`, `bit_len` = n * 8).
fn sha256_padded_byte(
  data : Bytes,
  n : Int32,
  total : Int32,
  bit_len : UInt64,
  i : Int32,
) -> UInt32 {
  if i < n {
    data.at(i).to_uint()
  } else if i == n {
    0x80U
  } else if i >= total - 8 {
    let shift = (total - 1 - i) * 8
    ((bit_len >> shift) & 0xFFUL).to_uint()
  } else {
    0U
  }
}

///|
fn sha256_digest(data : Bytes) -> Bytes {
  let n = data.length()
  let bit_len = n.to_uint64() * 8UL
  let total = (n + 9 + 63) / 64 * 64
  let h : FixedArray[UInt32] = [
    0x6a09e667U, 0xbb67ae85U, 0x3c6ef372U, 0xa54ff53aU, 0x510e527fU, 0x9b05688cU,
    0x1f83d9abU, 0x5be0cd19U,
  ]
  let w : FixedArray[UInt32] = FixedArray::make(64, 0U)
  let blocks = total / 64
  for blk in 0..<blocks {
    let base = blk * 64
    for j in 0..<16 {
      let i = base + j * 4
      w[j] = (sha256_padded_byte(data, n, total, bit_len, i) << 24) |
        (sha256_padded_byte(data, n, total, bit_len, i + 1) << 16) |
        (sha256_padded_byte(data, n, total, bit_len, i + 2) << 8) |
        sha256_padded_byte(data, n, total, bit_len, i + 3)
    }
    for j in 16..<64 {
      let x = w[j - 15]
      let y = w[j - 2]
      let s0 = rotr32(x, 7) ^ rotr32(x, 18) ^ (x >> 3)
      let s1 = rotr32(y, 17) ^ rotr32(y, 19) ^ (y >> 10)
      w[j] = w[j - 16] + s0 + w[j - 7] + s1
    }
    let mut aa = h[0]
    let mut bb = h[1]
    let mut cc = h[2]
    let mut dd = h[3]
    let mut ee = h[4]
    let mut ff = h[5]
    let mut gg = h[6]
    let mut hh = h[7]
    for j in 0..<64 {
      let s1 = rotr32(ee, 6) ^ rotr32(ee, 11) ^ rotr32(ee, 25)
      let ch = (ee & ff) ^ ((ee ^ 0xFFFFFFFFU) & gg)
      let temp1 = hh + s1 + ch + sha256_k[j] + w[j]
      let s0 = rotr32(aa, 2) ^ rotr32(aa, 13) ^ rotr32(aa, 22)
      let maj = (aa & bb) ^ (aa & cc) ^ (bb & cc)
      let temp2 = s0 + maj
      hh = gg
      gg = ff
      ff = ee
      ee = dd + temp1
      dd = cc
      cc = bb
      bb = aa
      aa = temp1 + temp2
    }
    h[0] = h[0] + aa
    h[1] = h[1] + bb
    h[2] = h[2] + cc
    h[3] = h[3] + dd
    h[4] = h[4] + ee
    h[5] = h[5] + ff
    h[6] = h[6] + gg
    h[7] = h[7] + hh
  }
  let out : Array[Byte] = Array::make(32, b'\x00')
  for i in 0..<8 {
    let word = h[i]
    for j in 0..<4 {
      out[i * 4 + j] = (word >> (24 - j * 8)).to_byte()
    }
  }
  Bytes::from_array(out)
}

///|
/// SHA-256 of `data`, as 64 lowercase hex characters.
pub fn sha256_hex(data : Bytes) -> String {
  @hex.encode(sha256_digest(data))
}
