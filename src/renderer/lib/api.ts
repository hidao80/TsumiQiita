import { invoke } from '@tauri-apps/api/core';
import { z } from 'zod';
import type { TsumiQiitaApi } from '../../shared/api';
import {
  ConfigSchema,
  LegacySettingsResultSchema,
  MarkdownFileSchema,
  PostResultSchema,
  VerifyTokenResultSchema,
} from '../../shared/schema';

/** コマンドを呼び、戻り値を検証する。戻り値はトークンを含みうるため、エラーに内容を載せない */
async function call<T>(schema: z.ZodType<T>, command: string, args?: Record<string, unknown>): Promise<T> {
  const parsed = schema.safeParse(await invoke(command, args));
  if (!parsed.success) throw new Error(`${command} の戻り値の形式が正しくありません`);
  return parsed.data;
}

const NullableStringSchema = z.string().nullable();

// Rustのコマンド（src-tauri/src/lib.rs）を呼ぶ。引数名はRust側のsnake_caseをcamelCaseにしたもの
export const api: TsumiQiitaApi = {
  selectTargetDir: async () => (await call(NullableStringSchema, 'select_target_dir')) ?? undefined,
  createArticle: async () => (await call(NullableStringSchema, 'create_article')) ?? undefined,
  listMarkdownFiles: (dir) => call(z.array(MarkdownFileSchema), 'list_markdown_files', { dir }),
  readFile: (path) => call(z.string(), 'read_file', { path }),
  writeFile: (path, content) => invoke('write_file', { path, content }),
  postItem: (token, body, id) => call(PostResultSchema, 'post_item', { token, body, itemId: id ?? null }),
  verifyToken: (token) => call(VerifyTokenResultSchema, 'verify_token', { token }),
  openExternal: (url) => invoke('open_external', { url }),
  readConfig: () => call(ConfigSchema.nullable(), 'read_config'),
  writeConfig: (key, value) => invoke('write_config', { key, value }),
  readToken: () => call(NullableStringSchema, 'read_token'),
  writeToken: (token) => invoke('write_token', { token }),
  readLegacySettings: () => call(LegacySettingsResultSchema, 'read_legacy_settings'),
};
