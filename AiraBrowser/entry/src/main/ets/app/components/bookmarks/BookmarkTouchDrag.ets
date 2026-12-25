// The row's long press owns recognition. Track its finger on the stable list or
// workspace so scrolling past a recycled row cannot change the drag source.
const BOOKMARK_TOUCH_MOVE_VP: number = 8;

export type BookmarkTouchResult = 'menu' | 'drop' | 'cancel';

export class BookmarkTouchDrag {
  private fingerId: number = -1;
  private originX: number = 0;
  private originY: number = 0;
  private moving: boolean = false;
  private onMove?: (x: number, y: number, offsetY: number) => void;
  private onFinish?: (result: BookmarkTouchResult) => void;

  get armed(): boolean {
    return this.onMove !== undefined;
  }

  hold(
    onMove: (x: number, y: number, offsetY: number) => void,
    onFinish: (result: BookmarkTouchResult) => void
  ): boolean {
    if (this.fingerId < 0 || this.armed) {
      return false;
    }
    this.onMove = onMove;
    this.onFinish = onFinish;
    return true;
  }

  observe(event: TouchEvent): void {
    if (event.source !== SourceType.TouchScreen) {
      return;
    }
    if (event.type === TouchType.Cancel || event.touches.length > 1) {
      this.finish('cancel');
      return;
    }
    const point = event.changedTouches[0] ?? event.touches[0];
    if (event.type === TouchType.Down) {
      this.finish('cancel');
      if (point !== undefined) {
        this.fingerId = point.id;
        this.originX = point.windowX;
        this.originY = point.windowY;
      }
      return;
    }
    if (this.fingerId < 0) {
      return;
    }
    if (point !== undefined && point.id !== this.fingerId) {
      this.finish('cancel');
      return;
    }
    if (event.type === TouchType.Up) {
      if (this.moving && point !== undefined) {
        this.onMove?.(point.windowX, point.windowY, point.windowY - this.originY);
      }
      this.finish(this.moving ? 'drop' : 'menu');
      return;
    }
    if (event.type !== TouchType.Move || point === undefined) {
      return;
    }
    if (!this.armed) {
      this.originX = point.windowX;
      this.originY = point.windowY;
      return;
    }
    const offsetY = point.windowY - this.originY;
    if (!this.moving && Math.hypot(point.windowX - this.originX, offsetY) < BOOKMARK_TOUCH_MOVE_VP) {
      return;
    }
    this.moving = true;
    this.onMove?.(point.windowX, point.windowY, offsetY);
  }

  clear(): void {
    this.fingerId = -1;
    this.moving = false;
    this.onMove = undefined;
    this.onFinish = undefined;
  }

  private finish(result: BookmarkTouchResult): void {
    const onFinish = this.onFinish;
    this.clear();
    onFinish?.(result);
  }
}
