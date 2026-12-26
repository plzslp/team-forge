import assert from 'node:assert/strict';
import test from 'node:test';
import { loginRetryRemaining, parseRetryAfter } from '../src/loginRateLimit.ts';

test('서버의 Retry-After 초 단위를 읽고 잘못된 값에는 기본 안내를 사용한다', () => {
  assert.equal(parseRetryAfter('300'), 300);
  assert.equal(parseRetryAfter('1'), 1);
  for (const value of [null, '', '0', '-1', '1.5', 'NaN', '9999999999999999999999', '86401']) {
    assert.equal(parseRetryAfter(value), undefined);
  }
});

test('대기 시간은 남은 밀리초를 올림하고 만료 후에는 다시 로그인할 수 있다', () => {
  assert.equal(loginRetryRemaining(301000, 1000), 300);
  assert.equal(loginRetryRemaining(301000, 300999), 1);
  assert.equal(loginRetryRemaining(301000, 301000), 0);
  assert.equal(loginRetryRemaining(301000, 302000), 0);
});
