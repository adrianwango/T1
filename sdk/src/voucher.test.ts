import { describe, expect, test } from 'bun:test';
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts';
import { recoverTypedDataAddress } from 'viem';
import {
  decodePayment,
  encodePayment,
  hashRequest,
  randomRequestId,
  signVoucher,
  voucherDomain,
  voucherTypes,
  type Voucher,
} from './voucher';

const vault = '0xbc43263890f3e7223d055c7f756d64170a0258f2' as const;
const account = privateKeyToAccount(generatePrivateKey());

function sample(): Voucher {
  return {
    owner: '0x000000000000000000000000000000000000dEaD',
    sessionKey: account.address,
    payee: '0x000000000000000000000000000000000000bEEF',
    amount: 5000n,
    requestId: randomRequestId(),
    deadline: BigInt(Math.floor(Date.now() / 1000) + 60),
    payloadHash: hashRequest('POST', '/v1/search', '{"query":"arc"}'),
  };
}

describe('voucher', () => {
  test('signature recovers to the session key', async () => {
    const v = sample();
    const sig = await signVoucher(account, { chainId: 5042002, vault }, v);
    const recovered = await recoverTypedDataAddress({
      domain: voucherDomain({ chainId: 5042002, vault }),
      types: voucherTypes,
      primaryType: 'Spend',
      message: v,
      signature: sig,
    });
    expect(recovered).toBe(account.address);
  });

  test('a different chain id recovers a different signer (no cross-chain replay)', async () => {
    const v = sample();
    const sig = await signVoucher(account, { chainId: 5042002, vault }, v);
    const recovered = await recoverTypedDataAddress({
      domain: voucherDomain({ chainId: 1, vault }),
      types: voucherTypes,
      primaryType: 'Spend',
      message: v,
      signature: sig,
    });
    expect(recovered).not.toBe(account.address);
  });

  test('payment header round-trips', async () => {
    const v = sample();
    const sig = await signVoucher(account, { chainId: 5042002, vault }, v);
    const decoded = decodePayment(encodePayment(v, sig));
    expect(decoded.voucher).toEqual(v);
    expect(decoded.signature).toBe(sig);
  });

  test('request hash depends on method, path and body', () => {
    const a = hashRequest('POST', '/v1/search', '{"q":1}');
    expect(hashRequest('POST', '/v1/search', '{"q":2}')).not.toBe(a);
    expect(hashRequest('GET', '/v1/search', '{"q":1}')).not.toBe(a);
    expect(hashRequest('post', '/v1/search', '{"q":1}')).toBe(a);
  });
});
