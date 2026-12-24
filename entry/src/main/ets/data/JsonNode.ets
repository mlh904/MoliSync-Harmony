// Tolerant JSON accessor used by the OpenList API layer.
// Fields differ between OpenList / AList versions, so every read has a safe fallback.
export class JsonNode {
  private value: Object;

  constructor(value: Object = new Map<string, string>()) {
    this.value = value ?? new Map<string, string>();
  }

  static parse(text: string): JsonNode {
    return new JsonNode(JSON.parse(text) as Object);
  }

  private object(): Record<string, Object> {
    return this.value as Record<string, Object>;
  }

  get(key: string): JsonNode {
    if (this.value === null || this.value === undefined || typeof this.value !== 'object') {
      return new JsonNode();
    }
    if (Array.isArray(this.value)) {
      return new JsonNode();
    }
    const field = this.object()[key];
    return new JsonNode(field === undefined || field === null ? new Map<string, string>() : field as Object);
  }

  has(key: string): boolean {
    if (this.value === null || typeof this.value !== 'object' || Array.isArray(this.value)) return false;
    return this.object()[key] !== undefined && this.object()[key] !== null;
  }

  isArray(): boolean { return Array.isArray(this.value); }

  isNull(): boolean { return this.value === null || this.value === undefined; }

  isObject(): boolean { return this.value !== null && this.value !== undefined && typeof this.value === 'object' && !Array.isArray(this.value); }

  list(): JsonNode[] {
    if (!Array.isArray(this.value)) return [];
    return (this.value as Object[]).map((item: Object): JsonNode => new JsonNode(item));
  }

  text(fallback: string = ''): string {
    if (typeof this.value === 'string') return this.value as string;
    if (typeof this.value === 'number' || typeof this.value === 'boolean') return `${this.value}`;
    return fallback;
  }

  number(fallback: number = 0): number {
    if (typeof this.value === 'number') {
      const n = this.value as number;
      return Number.isFinite(n) ? n : fallback;
    }
    if (typeof this.value === 'string') {
      const parsed = Number(this.value as string);
      return Number.isFinite(parsed) ? parsed : fallback;
    }
    return fallback;
  }

  bool(fallback: boolean = false): boolean {
    if (typeof this.value === 'boolean') return this.value as boolean;
    if (typeof this.value === 'string') {
      const s = (this.value as string).toLowerCase();
      if (s === 'true' || s === '1') return true;
      if (s === 'false' || s === '0') return false;
    }
    if (typeof this.value === 'number') return (this.value as number) !== 0;
    return fallback;
  }
}
