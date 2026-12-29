// 服务器管理列表：切换当前服务器、编辑、删除、添加。
import { runtime, bumpRevision } from './Runtime';
import { ServerConfig, SyncTask } from '../model/Models';

@Component
export struct ServerManage {
  @StorageLink('msRev') @Watch('onRev') rev: number = 0;
  @StorageProp('msStatusInset') statusInset: number = 0;
  @StorageProp('msNavInset') navInset: number = 0;
  @State servers: ServerConfig[] = [];
  @State activeId: string = '';
  @State swipeX: number = 0;
  onClose: () => void = () => {};
  private swipeArmed: boolean = false;
  onEdit: (serverId: string) => void = () => {};
  onAdd: () => void = () => {};

  aboutToAppear(): void { this.reload(); }
  onRev(): void { this.reload(); }

  private reload(): void {
    this.servers = runtime.store.servers.slice();
    this.activeId = runtime.store.activeServerId;
  }

  private switchTo(server: ServerConfig): void {
    runtime.store.setActiveServer(server.id).then(() => { bumpRevision(); }).catch(() => {});
  }

  private confirmDelete(server: ServerConfig): void {
    AlertDialog.show({
      title: '删除服务器',
      message: `将删除「${server.name}」以及它下面的所有同步任务和本地保存的 Token。确定删除吗？`,
      autoCancel: true,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: {
        value: '删除', fontColor: '#E5484D',
        action: () => { runtime.store.deleteServer(server.id).then(() => { bumpRevision(); runtime.refreshAllCards(); }).catch(() => {}); }
      }
    });
  }

  private taskCount(serverId: string): number {
    return runtime.store.tasks.filter((t: SyncTask): boolean => t.serverId === serverId).length;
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

  build() {
    Column() {
      Row() {
        Button() { SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('sys.color.icon_primary')]) }
          .width(44).height(44).backgroundColor(Color.Transparent).onClick(() => this.onClose())
        Text('服务器管理').fontSize(20).fontWeight(700).fontColor($r('sys.color.font_primary'))
        Blank()
        Button() { Row({ space: 4 }) { SymbolGlyph($r('sys.symbol.plus')).fontSize(18).fontColor([$r('sys.color.brand')]); Text('添加').fontSize(14).fontColor($r('sys.color.brand')) } }
          .height(40).backgroundColor(Color.Transparent).onClick(() => this.onAdd())
      }.width('100%').height(56)

      List({ space: 12 }) {
        ForEach(this.servers, (server: ServerConfig) => {
          ListItem() {
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                SymbolGlyph($r('sys.symbol.icloud')).fontSize(20).fontColor([$r('sys.color.icon_primary')])
                Text(server.name).fontSize(17).fontWeight(600).fontColor($r('sys.color.font_primary')).layoutWeight(1)
                if (server.id === this.activeId) {
                  Text('当前').fontSize(11).fontColor('#2EA44F').padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor('#1F2EA44F').borderRadius(10)
                }
              }.width('100%')
              Text(server.address).fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
              Text(`${this.taskCount(server.id)} 个同步任务`).fontSize(12).fontColor($r('sys.color.font_tertiary')).width('100%')
              Row({ space: 8 }) {
                if (server.id !== this.activeId) {
                  Button() {
                    Row({ space: 4 }) {
                      SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(16).fontColor([$r('sys.color.font_on_primary')])
                      Text('设为当前').fontSize(13).fontColor($r('sys.color.font_on_primary'))
                    }
                  }.height(40).borderRadius(20)
                    .backgroundColor($r('sys.color.brand'))
                    .onClick(() => this.switchTo(server))
                }
                Button() {
                  Row({ space: 4 }) {
                    SymbolGlyph($r('sys.symbol.square_and_pencil')).fontSize(16).fontColor([$r('sys.color.font_primary')])
                    Text('编辑').fontSize(13).fontColor($r('sys.color.font_primary'))
                  }
                }.height(40).borderRadius(20)
                  .backgroundColor($r('sys.color.comp_background_secondary'))
                  .onClick(() => this.onEdit(server.id))
                Button() {
                  Row({ space: 4 }) {
                    SymbolGlyph($r('sys.symbol.trash')).fontSize(16).fontColor(['#E5484D'])
                    Text('删除').fontSize(13).fontColor('#E5484D')
                  }
                }.height(40).borderRadius(20)
                  .backgroundColor(Color.Transparent)
                  .onClick(() => this.confirmDelete(server))
              }.width('100%').justifyContent(FlexAlign.End)
            }
            .width('100%').padding(16).borderRadius(20).backgroundColor($r('sys.color.background_secondary'))
          }
        }, (server: ServerConfig) => server.id)
      }
      .layoutWeight(1).width('100%').padding({ left: 16, right: 16 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })

      if (this.servers.length === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.icloud')).fontSize(44).fontColor([$r('sys.color.icon_tertiary')])
          Text('还没有服务器').fontSize(16).fontColor($r('sys.color.font_secondary'))
          Text('点右上角「添加」，填 OpenList 地址和 Token 就能连接').fontSize(13).fontColor($r('sys.color.font_tertiary'))
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      }
    }
    .width('100%').height('100%')
    .padding({ top: this.statusInset + 6, bottom: this.navInset + 6 })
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
