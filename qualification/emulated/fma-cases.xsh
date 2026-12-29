##! Generate binary32 round-to-nearest-even cases for NativeFMA.ExactDyadicOracle.
const unit = 8388608
const sign_bit = 2147483648
const threshold = 140737488355328

pure word(bits: Int) -> Result[Str] {
  bytes.pack_be(bits, 4)?.hex()
}

pure row(a: Int, c: Int, sign: Int, round_up: Bool) -> Result[Str] {
  let left = word(a + sign_bit - sign)?
  let right = word(c)?
  let addend = word(unit + sign)?
  let native = word(sign)?
  let expected = if round_up { addend } else { native }
  f"{left} {right} {addend} {native} {expected}"
}

cli main(output: Path) {
  let cases: List[Str] = collect {
    for sign in [0, sign_bit] {
      for exponent in range(1, 103) {
        yield row(exponent * unit, (104 - exponent) * unit, sign, true)?
        for i in range(1, 33) {
          let a = unit + i * 250000
          for delta in [-2, -1, 0, 1, 2] {
            # With biased exponents summing to 103, the product is a*c times
            # 2^-151 / 2^46. Subtract from FLT_MIN. Half a subnormal ULP
            # is 2^-150, and FLT_MIN is the even neighbor at equality.
            let c = threshold / a + delta
            let left = (exponent - 1) * unit + a
            let right = (102 - exponent) * unit + c
            yield row(left, right, sign, a * c <= threshold)?
          }
        }
      }
    }
  }
  output.write_lines(cases)
}
