// LazyForEach data sources (keeps long file lists smooth).
import { RunItem } from '../model/Models';
import { DetailRow } from '../model/DetailGroups';

export class RunItemDataSource implements IDataSource {
  private items: RunItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.items.length; }
  getData(index: number): RunItem { return this.items[index]; }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i = this.listeners.indexOf(listener);
    if (i >= 0) this.listeners.splice(i, 1);
  }

  setItems(next: RunItem[]): void {
    this.items = next;
    for (let i = 0; i < this.listeners.length; i++) this.listeners[i].onDataReloaded();
  }
}

export class StringDataSource implements IDataSource {
  private items: string[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.items.length; }
  getData(index: number): string { return this.items[index]; }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i = this.listeners.indexOf(listener);
    if (i >= 0) this.listeners.splice(i, 1);
  }

  setItems(next: string[]): void {
    this.items = next;
    for (let i = 0; i < this.listeners.length; i++) this.listeners[i].onDataReloaded();
  }
}

// 第十六轮：文件明细「文件夹行 + 文件行」的扁平列表数据源（文件夹折叠后行数会变）。
export class DetailRowDataSource implements IDataSource {
  private rows: DetailRow[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.rows.length; }
  getData(index: number): DetailRow { return this.rows[index]; }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i = this.listeners.indexOf(listener);
    if (i >= 0) this.listeners.splice(i, 1);
  }

  setItems(next: DetailRow[]): void {
    this.rows = next;
    for (let i = 0; i < this.listeners.length; i++) this.listeners[i].onDataReloaded();
  }
}
