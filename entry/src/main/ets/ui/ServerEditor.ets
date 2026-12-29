// 连接页 / 服务器编辑：名称、地址、Token；「测试连接」成功后才保存。
import { runtime, bumpRevision } from './Runtime';
import { normalizeBaseAddress, validateBaseAddress, OpenListClient } from '../api/OpenListClient';
import { OpenListFailure } from '../api/OpenListTypes';
import { ServerConfig } from '../model/Models';
import { ServerDraft } from '../data/AppStore';

@Component
export struct ServerEditor {
  @Prop serverId: string = '';
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State name: string = '';
  @State address: string = '';
  @State token: string = '';
  @State editing: boolean = false;
  @State busy: boolean = false;
  @State message: string = '';
  @State messageOk: boolean = false;
  @State swipeX: number = 0;
  onClose: () => void = () => {};
  private swipeArmed: boolean = false;
  onSaved: () => void = () => {};

  aboutToAppear(): void {
    if (this.serverId.length > 0) {
      const found = runtime.store.servers.find((s: ServerConfig): boolean => s.id === this.serverId);
      if (found !== undefined) {
        this.editing = true;
        this.name = found.name;
        this.address = found.address;
      }
    }
  }

  private async resolveToken(): Promise<string> {
    if (this.token.trim().length > 0) return this.token.trim();
    if (this.serverId.length > 0) {
      const found = runtime.store.servers.find((s: ServerConfig): boolean => s.id === this.serverId);
      if (found !== undefined) return await runtime.store.tokenFor(found);
    }
    return '';
  }

  private onSwipeStart(event: GestureEvent): void {
    const fingers = event.fingerList;
    this.swipeArmed = fingers !== undefined && fingers.length > 0 && fingers[0].localX < 48;
  }
  private onSwipeUpdate(event: GestureEvent): void {
    if (this.swipeArmed) this.swipeX = event.offsetX > 0 ? event.offsetX : 0;
  }
  private onSwipeEnd(): void {
    const moved = this.swipeX;
    const armed = this.swipeArmed;
    this.swipeX = 0;
    this.swipeArmed = false;
    if (armed && moved > 72) this.onClose();
  }

  private describe(error: Object): string {
    const failure = error as OpenListFailure;
    if (failure instanceof OpenListFailure) {
      if (failure.kind === 'auth') return 'Token 密钥不对或已过期（401）';
      if (failure.kind === 'timeout') return '连接超时：服务器没有及时响应';
      if (failure.kind === 'network') return `连不上服务器：${failure.message}`;
      return failure.message;
    }
    return '连接失败，请检查地址与网络';
  }

  private async testConnection(): Promise<void> {
    if (this.busy) return;
    const normalized = normalizeBaseAddress(this.address.trim());
    this.address = normalized;
    const invalid = validateBaseAddress(normalized);
    if (invalid.length > 0) { this.message = invalid; this.messageOk = false; return; }
    let token = '';
    try {
      token = await this.resolveToken();
    } catch (err) {
      this.message = `无法读取已保存的 Token：${(err as Error).message}`;
      this.messageOk = false;
      return;
    }
    if (token.length === 0) { this.message = '请填写 Token 密钥'; this.messageOk = false; return; }
    this.busy = true;
    this.message = '';
    try {
      const client = new OpenListClient(normalized, token);
      const listed = await client.testConnection();
      const draft: ServerDraft = { id: this.serverId, name: this.name, address: normalized, token: token };
      await runtime.store.saveServer(draft);
      bumpRevision();
      this.messageOk = true;
      this.message = `连接成功：根目录共 ${listed.total} 项，已保存`;
      this.onSaved();
    } catch (err) {
      this.messageOk = false;
      this.message = this.describe(err as Object);
    } finally {
      this.busy = false;
    }
  }

  private confirmDelete(): void {
    AlertDialog.show({
      title: '删除服务器',
      message: `将删除「${this.name.length > 0 ? this.name : this.address}」以及它下面的所有同步任务和本地保存的 Token。确定删除吗？`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除', fontColor: '#E5484D',
        action: () => {
          runtime.store.deleteServer(this.serverId).then(() => { bumpRevision(); runtime.refreshAllCards(); this.onClose(); }).catch(() => {});
        }
      }
    });
  }

  build() {
    Column() {
      Row() {
        Button() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.icon_primary')]) }
          .width(44).height(44).backgroundColor(Color.Transparent).onClick(() => this.onClose())
        Text(this.editing ? '编辑服务器' : '添加服务器').fontSize(20).fontWeight(700).fontColor($r('sys.color.font_primary'))
        Blank()
      }.width('100%').height(56)

      Scroll() {
        Column({ space: 14 }) {
          Text('填写你的 OpenList 地址和 Token 密钥；先测试连接，成功才会保存。')
            .fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')

          Column({ space: 6 }) {
            Text('名称（可空）').fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
            TextInput({ text: this.name, placeholder: '例如：家里的 NAS' })
              .fontSize(16).height(48).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary'))
              .onChange((value: string) => { this.name = value; })
          }.width('100%')

          Column({ space: 6 }) {
            Text('地址').fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
            TextInput({ text: this.address, placeholder: 'IP:端口 或 https://域名，如 192.168.1.10:5244' })
              .fontSize(16).height(48).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary'))
              .type(InputType.URL)
              .onChange((value: string) => { this.address = value; })
            Text('没写协议会自动补 http://，你也可以改成 https://').fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
          }.width('100%')

          Column({ space: 6 }) {
            Text('Token 密钥').fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
            TextInput({ text: this.token, placeholder: this.editing ? '留空则保持原 Token 不变' : 'OpenList 后台「设置 → 其他 → 令牌」' })
              .fontSize(16).height(48).borderRadius(14).backgroundColor($r('sys.color.comp_background_secondary'))
              .type(InputType.Password)
              .onChange((value: string) => { this.token = value; })
            Text('Token 只存本机安全存储（HUKS），不会写进日志、不会上传第三方。')
              .fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
          }.width('100%')

          if (this.message.length > 0) {
            Row({ space: 8 }) {
              SymbolGlyph(this.messageOk ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.exclamationmark_circle'))
                .fontSize(18).fontColor([this.messageOk ? '#2EA44F' : '#E5484D'])
              Text(this.message).fontSize(13).fontColor(this.messageOk ? '#2EA44F' : '#E5484D').layoutWeight(1)
            }.width('100%').padding(12).borderRadius(14)
              .backgroundColor(this.messageOk ? '#1F2EA44F' : '#1FE5484D')
          }

          Button() {
            Row({ space: 6 }) {
              SymbolGlyph(this.busy ? $r('sys.symbol.arrow_2_circlepath') : $r('sys.symbol.checkmark_circle_fill'))
                .fontSize(20).fontColor([$r('sys.color.font_on_primary')])
              Text(this.busy ? '正在连接…' : '测试连接').fontSize(16).fontWeight(600).fontColor($r('sys.color.font_on_primary'))
            }
          }.width('100%').height(50).borderRadius(25)
            .enabled(!this.busy)
            .backgroundColor($r('sys.color.brand'))
            .onClick(() => { this.testConnection(); })

          if (this.editing) {
            Button() {
              Row({ space: 6 }) {
                SymbolGlyph($r('sys.symbol.trash')).fontSize(18).fontColor(['#E5484D'])
                Text('删除这台服务器').fontSize(15).fontColor('#E5484D')
              }
            }.width('100%').height(46).borderRadius(23)
              .backgroundColor(Color.Transparent)
              .onClick(() => this.confirmDelete())
          }
        }.width('100%').padding({ left: 16, right: 16, bottom: 24 })
      }.layoutWeight(1).scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
    }
    .width('100%').height('100%')
    .padding({ top: this.statusInset + 6, bottom: this.navInset + 6, left: 8, right: 8 })
    .backgroundColor($r('sys.color.background_primary'))
    .translate({ x: this.swipeX })
    .priorityGesture(
      PanGesture({ direction: PanDirection.Right, distance: 16 })
        .onActionStart((event: GestureEvent) => { this.onSwipeStart(event); })
        .onActionUpdate((event: GestureEvent) => { this.onSwipeUpdate(event); })
        .onActionEnd(() => { this.onSwipeEnd(); })
        .onActionCancel(() => { this.swipeX = 0; this.swipeArmed = false; })
    )
  }
}
