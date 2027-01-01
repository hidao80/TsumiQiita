import { describe, expect, test } from 'bun:test';
import {
  ConfigSchema,
  LegacySettingsResultSchema,
  MarkdownFileSchema,
  PostResultSchema,
  VerifyTokenResultSchema,
} from './schema';

// 受け付ける値は、Rust側（src-tauri/src）のコマンドが返す形に合わせる
describe('Rustコマンドの戻り値の検証', () => {
  test.each([
    { ok: true, status: 201, id: 'abc123', url: 'https://qiita.com/tester/items/abc123' },
    { ok: true, status: 200 },
    { ok: false, status: 404, message: 'Not found', type: 'not_found' },
    { ok: false, status: 500 },
    { networkError: true },
  ])('投稿結果を受け付ける: %j', (value) => {
    expect(PostResultSchema.parse(value)).toEqual(value as never);
  });

  test.each([null, {}, { ok: true }, { ok: false }, { ok: true, status: 201, id: 1 }, { networkError: false }])(
    '不正な投稿結果を拒否する: %j',
    (value) => {
      expect(PostResultSchema.safeParse(value).success).toBe(false);
    },
  );

  test('トークン確認結果は、成功ならuserIdを必須とする', () => {
    expect(VerifyTokenResultSchema.safeParse({ ok: true, userId: 'tester' }).success).toBe(true);
    expect(VerifyTokenResultSchema.safeParse({ ok: false, status: 401 }).success).toBe(true);
    expect(VerifyTokenResultSchema.safeParse({ networkError: true }).success).toBe(true);
    expect(VerifyTokenResultSchema.safeParse({ ok: true }).success).toBe(false);
  });

  test('旧版の設定は、foundならvaluesを必須とする', () => {
    expect(LegacySettingsResultSchema.safeParse({ status: 'absent' }).success).toBe(true);
    expect(LegacySettingsResultSchema.safeParse({ status: 'found', values: { TOKEN: 't' } }).success).toBe(true);
    expect(LegacySettingsResultSchema.safeParse({ status: 'found' }).success).toBe(false);
    expect(LegacySettingsResultSchema.safeParse({ status: 'found', values: { TOKEN: 1 } }).success).toBe(false);
  });

  test('設定は一部のキーだけでもよく、未知のキーと文字列以外の値を拒否する', () => {
    expect(ConfigSchema.safeParse({}).success).toBe(true);
    expect(ConfigSchema.safeParse({ THEME: 'dark' }).success).toBe(true);
    expect(ConfigSchema.safeParse({ UNKNOWN: 'x' }).success).toBe(false);
    expect(ConfigSchema.safeParse({ THEME: 1 }).success).toBe(false);
  });

  test('ファイルはnameとpathを必須とする', () => {
    expect(MarkdownFileSchema.safeParse({ name: 'a.md', path: '/x/a.md' }).success).toBe(true);
    expect(MarkdownFileSchema.safeParse({ name: 'a.md' }).success).toBe(false);
  });
});
