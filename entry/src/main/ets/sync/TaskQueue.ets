// Pure FIFO queue for pending sync tasks (ADDENDUM: 队列与恢复).
// Kept free of ArkUI / kit imports so it can be unit-tested in Node.

export class TaskQueue {
  private items: string[] = [];

  list(): string[] { return this.items.slice(); }
  size(): number { return this.items.length; }
  has(id: string): boolean { return this.items.indexOf(id) >= 0; }

  add(id: string): boolean {
    if (id.length === 0 || this.has(id)) return false;
    this.items.push(id);
    return true;
  }

  remove(id: string): boolean {
    const i = this.items.indexOf(id);
    if (i < 0) return false;
    this.items.splice(i, 1);
    return true;
  }

  // Removes and returns the next id ('' when the queue is empty).
  shift(): string {
    if (this.items.length === 0) return '';
    const id = this.items[0];
    this.items.shift();
    return id;
  }

  moveUp(id: string): boolean {
    const i = this.items.indexOf(id);
    if (i <= 0) return false;
    const prev = this.items[i - 1];
    this.items[i - 1] = this.items[i];
    this.items[i] = prev;
    return true;
  }

  moveDown(id: string): boolean {
    const i = this.items.indexOf(id);
    if (i < 0 || i >= this.items.length - 1) return false;
    const next = this.items[i + 1];
    this.items[i + 1] = this.items[i];
    this.items[i] = next;
    return true;
  }

  clear(): void { this.items = []; }
}
