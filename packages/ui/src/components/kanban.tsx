"use client";

import type React from "react";
import {
  createContext,
  useContext,
  useEffect,
  useId,
  useRef,
  useState,
} from "react";
import { cn } from "@hardness/ui/lib/utils";

/** An item on the board. `column` is the id of the column it sits in. */
export interface KanbanItemData {
  /** The id of the column the item sits in. */
  column: string;
  /** Unique across the board. */
  id: string;
  /** Its title: the card's default content and what announcements say. */
  name: string;
}

/** A column of the board. */
export interface KanbanColumnData {
  /** Unique across the board; items point at it with `column`. */
  id: string;
  /** Its title: what announcements and the column's label say. */
  name: string;
}

/** Where an item sits: its column and its place there, 0 at the top. */
export interface KanbanSpot {
  column: string;
  index: number;
}

/** A move, as `onMoveStart` and `onMoveEnd` get it: one card from pick-up to drop. */
export interface KanbanMoveDetails {
  /** Where the item was when it was picked up. */
  from: KanbanSpot;
  /** The item's id. */
  id: string;
  /** Where it landed, or `null` when the drag was cancelled. */
  to: KanbanSpot | null;
}

/** A pointer drag past its threshold: the item, its target, the pointer. */
interface KanbanDrag extends KanbanSpot {
  id: string;
  offsetX: number;
  offsetY: number;
  width: number;
  x: number;
  y: number;
}

/** A pointer held on a card; it becomes a drag once it moves (or, on touch, once it is held). */
interface KanbanPress {
  active: boolean;
  id: string;
  offsetX: number;
  offsetY: number;
  startX: number;
  startY: number;
  timer: number;
  touch: boolean;
  width: number;
  x: number;
  y: number;
}

/** A keyboard lift: the item and the board as it was, for Escape. */
interface KanbanLift {
  id: string;
  snapshot: KanbanItemData[];
}

/** The little a pointer event gives the board: a PointerEvent fits it. */
interface PointerLike {
  button: number;
  clientX: number;
  clientY: number;
  currentTarget: EventTarget | null;
  pointerId: number;
  pointerType: string;
  target: EventTarget | null;
}

/** The little a key event gives the board: a KeyboardEvent fits it. */
interface KeyLike {
  currentTarget: EventTarget | null;
  key: string;
  preventDefault: () => void;
  target: EventTarget | null;
}

interface KanbanContextValue {
  columns: KanbanColumnData[];
  drag: KanbanDrag | null;
  helpId: string;
  items: KanbanItemData[];
  lift: string;
  onCancel: () => void;
  onDown: (id: string, event: PointerLike) => void;
  onKey: (id: string, event: KeyLike) => void;
  onLeave: (id: string) => void;
  onMove: (event: PointerLike) => void;
  onUp: (event: PointerLike) => void;
}

const KanbanContext = createContext({} as KanbanContextValue);

const KEYS = ["ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End"];

/** A press that starts on one of these keeps its own click: no drag. */
const OWN_POINTER =
  "a, button, input, select, textarea, [contenteditable], [data-kanban-no-drag]";

/** How far a mouse moves before a press becomes a drag, in pixels. */
const SLOP = 4;

/** How long a finger rests on a card before it lifts, in milliseconds. */
const HOLD = 250;

/** The band at a list's or board's edge that scrolls it during a drag. */
const EDGE = 48;

const isActivate = (key: string) => key === " " || key === "Enter";

const itemsIn = (items: KanbanItemData[], column: string) =>
  items.filter((item) => item.column === column);

const placeOf = (items: KanbanItemData[], id: string): KanbanSpot => {
  const column = items.find((item) => item.id === id)?.column ?? "";
  return {
    column,
    index: itemsIn(items, column).findIndex((item) => item.id === id),
  };
};

/** The items with one moved to `index` among the other items of `column`. */
const moveItem = <T extends KanbanItemData>(
  items: T[],
  id: string,
  column: string,
  index: number
): T[] => {
  const item = items.find((other) => other.id === id);
  if (item === undefined) {
    return items;
  }
  const rest = items.filter((other) => other.id !== id);
  const others = rest.filter((other) => other.column === column);
  const moved = { ...item, column };
  if (others.length === 0) {
    return [...rest, moved];
  }
  const anchor = others[Math.min(index, others.length - 1)];
  const at = rest.indexOf(anchor) + (index < others.length ? 0 : 1);
  return [...rest.slice(0, at), moved, ...rest.slice(at)];
};

/** The board root an element belongs to. */
const boardOf = (node: Element) =>
  node.closest("[data-kanban]")?.getAttribute("data-kanban") ?? "";

/** The column under a point, on this board. */
const columnAt = (board: string, x: number, y: number) =>
  document
    .elementsFromPoint(x, y)
    .find(
      (node) =>
        node instanceof HTMLElement &&
        node.dataset.kanbanColumn !== undefined &&
        boardOf(node) === board
    );

/** The place a pointer would drop on: the column under it and the gap among its other cards. */
const dropSpot = (
  board: string,
  x: number,
  y: number,
  held: string
): KanbanSpot | null => {
  const hit = columnAt(board, x, y);
  if (!(hit instanceof HTMLElement)) {
    return null;
  }
  const rows = Array.from(
    hit.querySelectorAll<HTMLElement>("[data-kanban-card]")
  ).filter((row) => row.dataset.kanbanCard !== held);
  const before = rows.findIndex((row) => {
    const box = row.getBoundingClientRect();
    return y < box.top + box.height / 2;
  });
  return {
    column: hit.dataset.kanbanColumn ?? "",
    index: before === -1 ? rows.length : before,
  };
};

/** How far to scroll toward an edge the pointer is near: faster closer in. */
const edgeStep = (at: number, start: number, end: number) => {
  if (at < start + EDGE) {
    return -Math.ceil(((start + EDGE - at) / EDGE) * 12);
  }
  if (at > end - EDGE) {
    return Math.ceil(((at - (end - EDGE)) / EDGE) * 12);
  }
  return 0;
};

/** Near an edge of a column's list or of the board, the pointer scrolls it. True when something scrolled. */
const edgeScroll = (board: string, x: number, y: number) => {
  let moved = false;
  const root = document.querySelector<HTMLElement>(`[data-kanban="${board}"]`);
  if (root !== null && root.scrollWidth > root.clientWidth) {
    const box = root.getBoundingClientRect();
    const step = edgeStep(x, box.left, box.right);
    const before = root.scrollLeft;
    root.scrollBy({ left: step });
    moved = moved || root.scrollLeft !== before;
  }
  const list = columnAt(board, x, y)?.querySelector<HTMLElement>(
    "[data-kanban-list]"
  );
  if (list && list.scrollHeight > list.clientHeight) {
    const box = list.getBoundingClientRect();
    const step = edgeStep(y, box.top, box.bottom);
    const before = list.scrollTop;
    list.scrollBy({ top: step });
    moved = moved || list.scrollTop !== before;
  }
  return moved;
};

/** Where an arrow, Home or End key takes a lifted item; null when it stays. */
const stepOf = (
  items: KanbanItemData[],
  columns: KanbanColumnData[],
  id: string,
  key: string,
  rtl: boolean
): KanbanSpot | null => {
  const here = placeOf(items, id);
  const size = itemsIn(items, here.column).length;
  if (key === "ArrowUp" || key === "Home") {
    const index = key === "Home" ? 0 : Math.max(0, here.index - 1);
    return index === here.index ? null : { column: here.column, index };
  }
  if (key === "ArrowDown" || key === "End") {
    const index = key === "End" ? size - 1 : Math.min(size - 1, here.index + 1);
    return index === here.index ? null : { column: here.column, index };
  }
  const at = columns.findIndex((column) => column.id === here.column);
  const next = columns[at + ((key === "ArrowRight") === rtl ? -1 : 1)];
  if (next === undefined) {
    return null;
  }
  return {
    column: next.id,
    index: Math.min(here.index, itemsIn(items, next.id).length),
  };
};

/** The drop line: which side of this card the dragged one would land on. */
const dropOf = (
  items: KanbanItemData[],
  drag: KanbanDrag | null,
  id: string
) => {
  if (drag === null || drag.id === id) {
    return "";
  }
  const rest = itemsIn(items, drag.column).filter(
    (other) => other.id !== drag.id
  );
  const at = rest.findIndex((other) => other.id === id);
  if (at === -1) {
    return "";
  }
  if (at === drag.index) {
    return "before";
  }
  return at === rest.length - 1 && drag.index === rest.length ? "after" : "";
};

/** Keeps a finger from scrolling the page while it drags a card. */
const holdStill = (event: Event) => {
  event.preventDefault();
};

const CARD =
  "relative rounded-lg border bg-card p-3 text-card-foreground text-sm shadow-xs [&_img]:pointer-events-none";

/** The line a dragged card would land on, at a card's top or bottom edge. */
const DROP_LINE =
  "data-[drop=after]:after:absolute data-[drop=before]:before:absolute data-[drop=after]:after:inset-x-1 data-[drop=before]:before:inset-x-1 data-[drop=before]:before:-top-[5px] data-[drop=after]:after:-bottom-[5px] data-[drop=after]:after:h-0.5 data-[drop=before]:before:h-0.5 data-[drop=after]:after:rounded-full data-[drop=before]:before:rounded-full data-[drop=after]:after:bg-primary data-[drop=before]:before:bg-primary";

export interface KanbanProviderProps<T extends KanbanItemData = KanbanItemData>
  extends Omit<React.ComponentProps<"div">, "defaultValue"> {
  /** The columns, in order: a `KanbanBoard` for each. Arrow keys move a lifted card along them. */
  columns: KanbanColumnData[];
  /** Called when a card is dropped, or its move is cancelled (`to` is `null`). */
  onMoveEnd?: (details: KanbanMoveDetails) => void;
  /** Called when a card is picked up, by the pointer or the keyboard. */
  onMoveStart?: (details: KanbanMoveDetails) => void;
  /** Called with every item, in order, after each move. Set `value` from it. */
  onValueChange?: (value: T[]) => void;
  /** The items, in order. Render each column's cards from it. */
  value: T[];
}

/**
 * The board: holds the items and the drag, and lays the columns out side
 * by side. A card moves with the pointer (a press that moves, or a finger
 * held still for a moment) or the keyboard (Space or Enter lifts it, the
 * arrows move it, Space or Enter drops it, and so does moving focus away,
 * Escape puts it back), and a polite live region says each move.
 */
export const KanbanProvider = <T extends KanbanItemData = KanbanItemData>(
  props: KanbanProviderProps<T>
) => {
  const {
    children,
    className,
    columns,
    onMoveEnd,
    onMoveStart,
    onValueChange,
    value,
    ...rest
  } = props;
  const board = useId();
  const helpId = `${board}-help`;
  const press = useRef<KanbanPress | null>(null);
  const refocus = useRef("");
  const [drag, setDrag] = useState<KanbanDrag | null>(null);
  const [lift, setLift] = useState<KanbanLift | null>(null);
  const [said, setSaid] = useState("");
  const [turn, setTurn] = useState(0);
  const items = value;

  // After a move the card can be a new node: put focus back on it.
  // biome-ignore lint/correctness/useExhaustiveDependencies: `turn` is the trigger, one per move
  useEffect(() => {
    if (refocus.current !== "") {
      const selector = `[data-kanban="${board}"] [data-kanban-card="${refocus.current}"]`;
      refocus.current = "";
      requestAnimationFrame(() =>
        document.querySelector<HTMLElement>(selector)?.focus()
      );
    }
  }, [turn]);

  const land = (id: string) => {
    refocus.current = id;
    setTurn(turn + 1);
  };

  /** A polite region reads only a change: the same words twice in a row get a trailing no-break space. */
  const say = (message: string) => {
    setSaid((previous) =>
      previous === message ? `${message}\u00a0` : message
    );
  };

  const commit = (next: T[]) => {
    onValueChange?.(next);
  };

  const nameOf = (id: string) =>
    items.find((item) => item.id === id)?.name ?? "";
  const columnName = (id: string) =>
    columns.find((column) => column.id === id)?.name ?? id;
  const placeWords = (list: KanbanItemData[], id: string) => {
    const spot = placeOf(list, id);
    return `${columnName(spot.column)}, position ${spot.index + 1} of ${itemsIn(list, spot.column).length}`;
  };

  const dragOf = (held: KanbanPress, spot: KanbanSpot | null): KanbanDrag => ({
    column: spot?.column ?? "",
    id: held.id,
    index: spot?.index ?? 0,
    offsetX: held.offsetX,
    offsetY: held.offsetY,
    width: held.width,
    x: held.x,
    y: held.y,
  });

  /** While a drag is held near an edge, keep scrolling, and keep the drop line where the pointer is. */
  const follow = () => {
    const held = press.current;
    if (held === null || !held.active) {
      return;
    }
    if (edgeScroll(board, held.x, held.y)) {
      setDrag(dragOf(held, dropSpot(board, held.x, held.y, held.id)));
    }
    requestAnimationFrame(follow);
  };

  const begin = (held: KanbanPress) => {
    held.active = true;
    if (held.touch) {
      window.addEventListener("touchmove", holdStill, { passive: false });
    }
    const from = placeOf(items, held.id);
    setDrag(dragOf(held, from));
    say(
      `Picked up ${nameOf(held.id)} from ${columnName(from.column)}. Drop it on a column.`
    );
    onMoveStart?.({ from, id: held.id, to: from });
    requestAnimationFrame(follow);
  };

  const finish = () => {
    const held = press.current;
    press.current = null;
    if (held !== null) {
      window.clearTimeout(held.timer);
    }
    window.removeEventListener("touchmove", holdStill);
    return held;
  };

  // Pointer: a press on a card. It stays a click until it moves (or a finger holds still).
  const grab = (id: string, event: PointerLike) => {
    const card = event.currentTarget as HTMLElement;
    const start = event.target as Element;
    if (event.button !== 0 || start.closest(OWN_POINTER) !== null) {
      return;
    }
    // A press comes before the focus moves: end a keyboard lift here, so this press can drag.
    if (lift !== null) {
      dropLift(lift.id, lift);
    }
    card.setPointerCapture(event.pointerId);
    const box = card.getBoundingClientRect();
    const held: KanbanPress = {
      active: false,
      id,
      offsetX: event.clientX - box.left,
      offsetY: event.clientY - box.top,
      startX: event.clientX,
      startY: event.clientY,
      timer: 0,
      touch: event.pointerType === "touch",
      width: box.width,
      x: event.clientX,
      y: event.clientY,
    };
    if (held.touch) {
      held.timer = window.setTimeout(() => {
        if (press.current === held) {
          begin(held);
        }
      }, HOLD);
    }
    press.current = held;
  };

  const track = (event: PointerLike) => {
    const held = press.current;
    if (held === null) {
      return;
    }
    held.x = event.clientX;
    held.y = event.clientY;
    const far =
      Math.hypot(event.clientX - held.startX, event.clientY - held.startY) >
      (held.touch ? SLOP * 2 : SLOP);
    if (!held.active) {
      if (far && held.touch) {
        finish();
      } else if (far) {
        begin(held);
      }
      return;
    }
    const spot = dropSpot(board, event.clientX, event.clientY, held.id);
    if (spot !== null && drag !== null && spot.column !== drag.column) {
      say(`${nameOf(held.id)} is over ${columnName(spot.column)}.`);
    }
    setDrag(dragOf(held, spot));
  };

  const release = (event: PointerLike) => {
    const held = finish();
    if (held === null || !held.active) {
      return;
    }
    setDrag(null);
    const from = placeOf(items, held.id);
    const spot = dropSpot(board, event.clientX, event.clientY, held.id);
    const name = nameOf(held.id);
    land(held.id);
    if (spot === null) {
      say(
        `Dropped outside the board. ${name} stays in ${placeWords(items, held.id)}.`
      );
      onMoveEnd?.({ from, id: held.id, to: null });
      return;
    }
    if (spot.column === from.column && spot.index === from.index) {
      say(`${name} stays in ${placeWords(items, held.id)}.`);
      onMoveEnd?.({ from, id: held.id, to: from });
      return;
    }
    const next = moveItem(items, held.id, spot.column, spot.index);
    commit(next);
    say(`Dropped ${name} in ${placeWords(next, held.id)}.`);
    onMoveEnd?.({ from, id: held.id, to: placeOf(next, held.id) });
  };

  const cancelPointer = () => {
    const held = finish();
    if (held === null || !held.active) {
      return;
    }
    setDrag(null);
    land(held.id);
    say(
      `Cancelled. ${nameOf(held.id)} stays in ${placeWords(items, held.id)}.`
    );
    onMoveEnd?.({ from: placeOf(items, held.id), id: held.id, to: null });
  };

  // Keyboard: Space or Enter lifts the card, the arrows move it, Space or Enter drops it, Escape cancels.
  const pickUp = (id: string) => {
    const from = placeOf(items, id);
    setLift({ id, snapshot: items });
    say(
      `Picked up ${nameOf(id)}, ${placeWords(items, id)}. The arrow keys move it, Space drops it, Escape cancels.`
    );
    onMoveStart?.({ from, id, to: from });
  };

  const dropLift = (id: string, held: KanbanLift) => {
    setLift(null);
    say(`Dropped ${nameOf(id)} in ${placeWords(items, id)}.`);
    onMoveEnd?.({
      from: placeOf(held.snapshot, id),
      id,
      to: placeOf(items, id),
    });
  };

  const cancelLift = (id: string, held: KanbanLift) => {
    commit(held.snapshot as T[]);
    setLift(null);
    land(id);
    say(
      `Cancelled. ${nameOf(id)} is back in ${placeWords(held.snapshot, id)}.`
    );
    onMoveEnd?.({ from: placeOf(held.snapshot, id), id, to: null });
  };

  const stepLift = (id: string, key: string, rtl: boolean) => {
    const target = stepOf(items, columns, id, key, rtl);
    if (target === null) {
      say(`${nameOf(id)} can't move further that way.`);
      return;
    }
    const next = moveItem(items, id, target.column, target.index);
    commit(next);
    land(id);
    say(`${nameOf(id)}: ${placeWords(next, id)}.`);
  };

  /** A key on a lifted card: drop, cancel, or step. */
  const moveKey = (id: string, event: KeyLike, held: KanbanLift) => {
    const { key } = event;
    if (isActivate(key)) {
      event.preventDefault();
      dropLift(id, held);
    } else if (key === "Tab") {
      dropLift(id, held);
    } else if (key === "Escape") {
      event.preventDefault();
      cancelLift(id, held);
    } else if (KEYS.includes(key)) {
      event.preventDefault();
      stepLift(
        id,
        key,
        getComputedStyle(event.currentTarget as HTMLElement).direction === "rtl"
      );
    }
  };

  const pressKey = (id: string, event: KeyLike) => {
    const { key } = event;
    if (drag !== null) {
      if (key === "Escape") {
        event.preventDefault();
        cancelPointer();
      }
      return;
    }
    if (event.target !== event.currentTarget) {
      return;
    }
    if (lift === null || lift.id !== id) {
      if (isActivate(key)) {
        event.preventDefault();
        if (lift !== null) {
          dropLift(lift.id, lift);
        }
        pickUp(id);
      }
      return;
    }
    moveKey(id, event, lift);
  };

  /** Focus left a card: a lifted one is dropped where it is, as Tab does, unless the blur is its own move to a new place. */
  const leave = (id: string) => {
    if (lift !== null && lift.id === id && refocus.current !== id) {
      dropLift(id, lift);
    }
  };

  return (
    <KanbanContext.Provider
      value={{
        columns,
        drag,
        helpId,
        items,
        lift: lift === null ? "" : lift.id,
        onCancel: cancelPointer,
        onDown: grab,
        onKey: pressKey,
        onLeave: leave,
        onMove: track,
        onUp: release,
      }}
    >
      <div
        className={cn(
          "grid w-full auto-cols-[minmax(11rem,1fr)] grid-flow-col auto-rows-[minmax(0,1fr)] gap-4 overflow-x-auto data-dragging:select-none",
          className
        )}
        data-dragging={drag === null ? undefined : ""}
        data-kanban={board}
        data-slot="kanban"
        {...rest}
      >
        {children}
        <p className="sr-only" id={helpId}>
          Press Space or Enter to pick up a card. The arrow keys move it, Space
          or Enter drops it, and Escape cancels.
        </p>
        <p aria-live="polite" className="sr-only" role="status">
          {said}
        </p>
      </div>
    </KanbanContext.Provider>
  );
};

export interface KanbanBoardProps extends React.ComponentProps<"div"> {
  /** The id of the column this board shows. */
  id: string;
}

/** One column: the drop target for its cards, ringed while a card is over it. */
export const KanbanBoard = (props: KanbanBoardProps) => {
  const { className, id, ...rest } = props;
  const { columns, drag } = useContext(KanbanContext);
  const name = columns.find((column) => column.id === id)?.name ?? id;

  return (
    // biome-ignore lint/a11y/useSemanticElements: a <fieldset> brings its own border, padding and minimum width; this is one labelled group.
    <div
      aria-label={name}
      className={cn(
        "flex min-h-40 min-w-0 flex-col overflow-hidden rounded-xl border bg-muted/50 ring-2 ring-transparent ring-inset transition-shadow duration-150 data-over:ring-primary motion-reduce:transition-none",
        className
      )}
      data-kanban-column={id}
      data-over={drag !== null && drag.column === id ? "" : undefined}
      data-slot="kanban-board"
      role="group"
      {...rest}
    />
  );
};

export type KanbanHeaderProps = React.ComponentProps<"div">;

/** A column's title row. */
export const KanbanHeader = (props: KanbanHeaderProps) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "flex shrink-0 items-center gap-2 border-b px-3 py-2.5 font-medium text-sm",
        className
      )}
      data-slot="kanban-header"
      {...rest}
    />
  );
};

export type KanbanCardsProps = React.ComponentProps<"div">;

/** A column's cards, in order. It scrolls when the board has a height. */
export const KanbanCards = (props: KanbanCardsProps) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "flex min-h-0 flex-1 flex-col gap-2 overflow-y-auto overscroll-contain p-2",
        className
      )}
      data-kanban-list=""
      data-slot="kanban-cards"
      {...rest}
    />
  );
};

export interface KanbanCardProps
  extends Omit<React.ComponentProps<"div">, "id"> {
  /** The item's id. */
  id: string;
  /** The item's name: the card's content when it has no children. */
  name: string;
}

/**
 * A card: focusable, and dragged by any part of it that isn't a control of
 * its own (a link, a button, a field, or anything marked
 * `data-kanban-no-drag`). While it is dragged, a copy follows the pointer
 * and the card stays dimmed in place.
 */
export const KanbanCard = (props: KanbanCardProps) => {
  const {
    children,
    className,
    id,
    name,
    onBlur,
    onKeyDown,
    onPointerCancel,
    onPointerDown,
    onPointerMove,
    onPointerUp,
    ...rest
  } = props;
  const {
    drag,
    helpId,
    items,
    lift,
    onCancel,
    onDown,
    onKey,
    onLeave,
    onMove,
    onUp,
  } = useContext(KanbanContext);
  const held = drag !== null && drag.id === id;

  return (
    <>
      {/* biome-ignore lint/a11y/useSemanticElements: a <button> can't hold the content, which can be blocks and controls of its own. */}
      <div
        aria-describedby={helpId}
        // Only a lifted card is pressed: `false` would make every card a toggle read as "not pressed".
        aria-pressed={lift === id ? true : undefined}
        aria-roledescription="draggable card"
        className={cn(
          CARD,
          "cursor-grab touch-manipulation select-none outline-none transition-[opacity,box-shadow] duration-150 [-webkit-touch-callout:none] focus-visible:ring-[3px] focus-visible:ring-ring/50 active:cursor-grabbing data-held:opacity-40 data-lifted:shadow-md data-lifted:ring-2 data-lifted:ring-primary motion-reduce:transition-none",
          DROP_LINE,
          className
        )}
        data-drop={dropOf(items, drag, id)}
        data-held={held ? "" : undefined}
        data-kanban-card={id}
        data-lifted={lift === id ? "" : undefined}
        data-slot="kanban-card"
        role="button"
        tabIndex={0}
        {...rest}
        onBlur={(event: React.FocusEvent<HTMLDivElement>) => {
          onBlur?.(event);
          onLeave(id);
        }}
        onKeyDown={(event) => {
          onKeyDown?.(event);
          onKey(id, event);
        }}
        onPointerCancel={(event) => {
          onPointerCancel?.(event);
          onCancel();
        }}
        onPointerDown={(event) => {
          onPointerDown?.(event);
          onDown(id, event);
        }}
        onPointerMove={(event) => {
          onPointerMove?.(event);
          onMove(event);
        }}
        onPointerUp={(event) => {
          onPointerUp?.(event);
          onUp(event);
        }}
      >
        {children ?? <p className="m-0 font-medium text-sm">{name}</p>}
      </div>
      {held && drag !== null ? (
        <div
          aria-hidden="true"
          className={cn(
            CARD,
            "pointer-events-none fixed z-50 rotate-2 cursor-grabbing shadow-lg ring-2 ring-primary motion-reduce:rotate-0 rtl:-rotate-2",
            className
          )}
          data-slot="kanban-card-overlay"
          style={{
            left: `${drag.x - drag.offsetX}px`,
            top: `${drag.y - drag.offsetY}px`,
            width: `${drag.width}px`,
          }}
        >
          {children ?? <p className="m-0 font-medium text-sm">{name}</p>}
        </div>
      ) : null}
    </>
  );
};
