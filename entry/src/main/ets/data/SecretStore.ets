import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

// OpenList tokens live only in the system Asset Store (HUKS-backed secure storage).
// They are never written to Preferences, logs, crash text or any remote service.
export class SecretStore {
  private static aliasOf(credentialId: string): Uint8Array {
    return new util.TextEncoder().encodeInto(`molisync.openlist.token.${credentialId}`);
  }

  static async put(credentialId: string, token: string): Promise<void> {
    const attrs: asset.AssetMap = new Map();
    attrs.set(asset.Tag.ALIAS, SecretStore.aliasOf(credentialId));
    attrs.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(token));
    attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attrs.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    await asset.add(attrs);
  }

  static async get(credentialId: string): Promise<string> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, SecretStore.aliasOf(credentialId));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    const result = await asset.query(query);
    if (result.length === 0) throw new Error('无法读取安全凭证，请重新编辑服务器并填写 Token');
    const secret = result[0].get(asset.Tag.SECRET) as Uint8Array;
    if (!secret || secret.length === 0) throw new Error('安全凭证为空，请重新填写 Token');
    return util.TextDecoder.create('utf-8').decodeWithStream(secret);
  }

  static async remove(credentialId: string): Promise<void> {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, SecretStore.aliasOf(credentialId));
    await asset.remove(query);
  }
}
