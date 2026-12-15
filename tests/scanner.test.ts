import { describe, expect, it } from 'vitest'
import { pickCode } from '../src/scanner'

describe('pickCode', () => {
  it('takes a code as printed, in any case or spacing', () => {
    expect(pickCode('HV-7K4M-Q2XD', 'HV')).toBe('HV-7K4M-Q2XD')
    expect(pickCode(' hgc 7k4m q2xd ', 'HGC')).toBe('HGC-7K4M-Q2XD')
    expect(pickCode('7K4MQ2XD', 'HGC')).toBe('HGC-7K4M-Q2XD')
  })
  it('finds the code inside a link or text', () => {
    expect(pickCode('https://example.com/gift?c=HGC-7K4M-Q2XD&x=1', 'HGC')).toBe('HGC-7K4M-Q2XD')
    expect(pickCode('Your voucher: HV7K4MQ2XD. Enjoy!', 'HV')).toBe('HV-7K4M-Q2XD')
  })
  it('says no to anything else', () => {
    expect(pickCode('HV-7K4M-Q2XD', 'HGC')).toBeNull()
    expect(pickCode('HGC-7K4M-Q2X', 'HGC')).toBeNull()
    expect(pickCode('HGC-7K4M-Q2XD9', 'HGC')).toBeNull()
    expect(pickCode('HGC-1K4M-Q2XD', 'HGC')).toBeNull() // 1 is never used in codes
    expect(pickCode('https://example.com', 'HV')).toBeNull()
    expect(pickCode('', 'HV')).toBeNull()
  })
})
