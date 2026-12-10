"use client";

import {
  createTokenInputController,
  type Token,
  TokenInput,
  TokenInputEditor,
  TokenInputToken,
  TokenInputTokenRemove,
  type TokenInputValue,
  type TokenInputValueChangeDetails,
} from "@ui-sdk/react/token-input";
import { XIcon } from "lucide-react";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";
import { buttonVariants } from "@hardness/ui/components/button";
import { inputClassName } from "@hardness/ui/components/input";
import {
  InputGroupButton,
  inputGroupButtonVariants,
  inputGroupVariants,
} from "@hardness/ui/components/input-group";

type TagsInputSize = "sm" | "md" | "lg";

// The control's height for each size.
const inputGroupSizeClassName: Record<TagsInputSize, string> = {
  lg: "h-9",
  md: "",
  sm: "h-7",
};

interface TagsInputSizeProps {
  /**
   * The size of the control.
   *
   * @default "md"
   */
  size?: TagsInputSize;
}

export interface TagsInputValueChangeDetails {
  value: string[];
}

export interface TagsInputInputValueChangeDetails {
  inputValue: string;
}

export interface TagsInputHighlightChangeDetails {
  highlightedValue: string | null;
}

export interface TagsInputValidityChangeDetails {
  /** `rangeOverflow` past `max`, `invalidTag` when `validate` refuses one. */
  reason: "rangeOverflow" | "invalidTag";
}

export interface TagsInputValidateArgs {
  /** The tag about to be added, sanitized; for a paste, the whole text. */
  inputValue: string;
  /** The tags already there. */
  value: string[];
}

export interface TagsInputElementIds {
  clearBtn?: string;
  control?: string;
  hiddenInput?: string;
  /** The text field's id, which a `<label for>` names. */
  input?: string;
  root?: string;
}

export interface TagsInputTranslations {
  /** The clear button's name. */
  clearTriggerLabel?: string;
}

export interface UseTagsInputProps {
  /**
   * Whether pasted text becomes tags, split on the delimiter.
   *
   * @default false
   */
  addOnPaste?: boolean;
  /**
   * Whether the same tag can be added twice.
   *
   * @default false
   */
  allowDuplicates?: boolean;
  /** Whether tags can go past `max`, which marks the input invalid. */
  allowOverflow?: boolean;
  autoFocus?: boolean;
  /** What leaving the field does with the typed text: add it, or clear it. */
  blurBehavior?: "add" | "clear";
  defaultInputValue?: string;
  /** The tags at first, when uncontrolled. A form reset returns to them. */
  defaultValue?: string[];
  /**
   * The key that adds the typed tag, and what a paste splits on.
   *
   * @default ","
   */
  delimiter?: string | RegExp;
  disabled?: boolean;
  /**
   * Whether double-clicking a tag, or Enter on a selected one, edits it.
   *
   * @default true
   */
  editable?: boolean;
  /** The id of a form to belong to, when the input isn't inside it. */
  form?: string;
  /** The id the parts' ids start from. */
  id?: string;
  ids?: TagsInputElementIds;
  /** The text being typed, to control it. */
  inputValue?: string;
  invalid?: boolean;
  /**
   * The most tags. A paste with `addOnPaste` can go past it, as on Ark,
   * which marks the input invalid.
   *
   * @default Infinity
   */
  max?: number;
  /** The longest text the field takes. */
  maxLength?: number;
  /** The name the tags submit under, joined with `", "`. */
  name?: string;
  /** Runs when Backspace or Delete selects a tag, before removing it. */
  onHighlightChange?: (details: TagsInputHighlightChangeDetails) => void;
  onInputValueChange?: (details: TagsInputInputValueChangeDetails) => void;
  onValueChange?: (details: TagsInputValueChangeDetails) => void;
  /** Runs when a tag is refused: past `max`, or by `validate`. */
  onValueInvalid?: (details: TagsInputValidityChangeDetails) => void;
  /** Shown while there are no tags and no text. */
  placeholder?: string;
  readOnly?: boolean;
  required?: boolean;
  /**
   * Cleans a tag before it's added.
   *
   * @default (value) => value.trim()
   */
  sanitizeValue?: (value: string) => string;
  translations?: TagsInputTranslations;
  /** Whether a tag can be added. */
  validate?: (details: TagsInputValidateArgs) => boolean;
  /** The tags, to control them. */
  value?: string[];
}

export interface TagsInputItemState {
  disabled: boolean;
  editing: boolean;
  highlighted: boolean;
  id: string;
}

export interface TagsInputApi {
  addValue: (value: string) => void;
  /** Whether the tags have reached `max`. */
  atMax: boolean;
  clearInputValue: () => void;
  /** Removes the tag with this value, or every tag and the text. */
  clearValue: (value?: string) => void;
  count: number;
  /** Whether there are no tags. */
  empty: boolean;
  focus: () => void;
  getItemState: (props: {
    index: number | string;
    value: string;
    disabled?: boolean;
  }) => TagsInputItemState;
  inputValue: string;
  setInputValue: (value: string) => void;
  setValue: (value: string[]) => void;
  setValueAtIndex: (index: number, value: string) => void;
  value: string[];
  /** The tags, joined with `", "`, as a form submits them. */
  valueAsString: string;
}

type Segments = TokenInputValue;

interface ItemRegistration {
  owner: object;
  props: TagsInputItemProps;
}

interface TagsInputActions {
  blur: () => void;
  cancelEdit: () => void;
  commit: () => void;
  onTokenChange: (
    next: Segments,
    details: TokenInputValueChangeDetails
  ) => void;
  reportHighlight: (value: string | null) => void;
  reset: () => void;
  startEdit: (tokenId: string) => void;
  submitEdit: (draft: string) => void;
}

interface TagsInputInternal {
  actions: TagsInputActions;
  controller: ReturnType<typeof createTokenInputController>;
  /** The id of the token being edited. */
  editing: string | null;
  interactive: boolean;
  invalid: boolean;
  props: UseTagsInputProps;
  segments: Segments;
}

// What `useTagsInput` hands its provider, apart from the public api.
const internals = new WeakMap<TagsInputApi, TagsInputInternal>();

const TagsInputApiContext = React.createContext<TagsInputApi | null>(null);

const ItemsContext = React.createContext<React.RefObject<
  Map<string, ItemRegistration>
> | null>(null);

const TokenItemContext = React.createContext<{
  token: Token;
  editing: boolean;
} | null>(null);

const isToken = (segment: Segments[number]): segment is Token =>
  typeof segment !== "string";

const tagsOf = (segments: Segments) =>
  segments.filter(isToken).map((token) => token.value);

const textOf = (segments: Segments) =>
  segments.filter((segment) => typeof segment === "string").join("");

const sameTags = (a: readonly string[], b: readonly string[]) =>
  a.length === b.length && a.every((tag, index) => tag === b[index]);

const tokenFor = (value: string): Token => ({
  label: value,
  type: "tag",
  value,
});

// Ids from the tag's value, so the server and the browser agree on them.
const withIds = (baseId: string, segments: Segments): Segments => {
  const taken = new Set<string>();
  return segments.map((segment) => {
    if (!isToken(segment)) {
      return segment;
    }
    let id = segment.id ?? `${baseId}-${segment.value}`;
    for (let n = 2; taken.has(id); n += 1) {
      id = `${baseId}-${segment.value}-${n}`;
    }
    taken.add(id);
    return id === segment.id ? segment : { ...segment, id };
  });
};

// New segments for tags and text set from outside, keeping the tokens that
// stay (and so their DOM) and the text where it was.
const rebuild = (
  previous: Segments,
  value: readonly string[],
  inputValue: string
): Segments => {
  const unused = previous.filter(isToken);
  const tokens = value.map((tag) => {
    const index = unused.findIndex((token) => token.value === tag);
    return index === -1 ? tokenFor(tag) : (unused.splice(index, 1)[0] as Token);
  });
  if (!sameTags(tagsOf(previous), value)) {
    return inputValue ? [...tokens, inputValue] : tokens;
  }
  const at = previous.findIndex((segment) => typeof segment === "string");
  if (at === -1) {
    return inputValue ? [...tokens, inputValue] : tokens;
  }
  const before = previous.slice(0, at).filter(isToken).length;
  return [...tokens.slice(0, before), inputValue, ...tokens.slice(before)];
};

const withoutText = (segments: Segments) => segments.filter(isToken);

// The typed text becomes a tag where it was typed.
const textToTag = (segments: Segments, tag: string): Segments => {
  let at = segments.length;
  segments.forEach((segment, index) => {
    if (typeof segment === "string" && segment.trim()) {
      at = index;
    }
  });
  const tokens = withoutText(segments);
  const position = segments.slice(0, at).filter(isToken).length;
  return [
    ...tokens.slice(0, position),
    tokenFor(tag),
    ...tokens.slice(position),
  ];
};

const isDelimiterKey = (key: string, delimiter: string | RegExp) => {
  if (typeof delimiter === "string") {
    return key === delimiter;
  }
  if (key.length !== 1) {
    return false;
  }
  return new RegExp(delimiter.source, delimiter.flags.replace("g", "")).test(
    key
  );
};

const defaultSanitize = (value: string) => value.trim();

interface Latest {
  baseId: string;
  editing: string | null;
  highlighted: string | null;
  initialValue: string[];
  inputValue: string;
  props: UseTagsInputProps;
  segments: Segments;
  value: string[];
}

const createActions = (
  latest: React.RefObject<Latest>,
  set: {
    segments: (next: Segments) => void;
    value: (next: string[]) => void;
    inputValue: (next: string) => void;
    editing: (next: string | null) => void;
    highlighted: (next: string | null) => void;
  },
  controller: ReturnType<typeof createTokenInputController>
) => {
  const sanitize = (text: string) =>
    (latest.current.props.sanitizeValue ?? defaultSanitize)(text);

  const apply = (proposed: Segments) => {
    const {
      baseId,
      props: options,
      value: previous,
      inputValue: previousText,
    } = latest.current;
    const next = withIds(baseId, proposed);
    const tags = tagsOf(next);
    const text = textOf(next);
    latest.current.segments = next;
    set.segments(next);
    if (!sameTags(tags, previous)) {
      latest.current.value = tags;
      if (options.value === undefined) {
        set.value(tags);
      }
      options.onValueChange?.({ value: tags });
      const limit = options.max ?? Number.POSITIVE_INFINITY;
      if (tags.length > limit && tags.length > previous.length) {
        options.onValueInvalid?.({ reason: "rangeOverflow" });
      }
    }
    if (text !== previousText) {
      latest.current.inputValue = text;
      if (options.inputValue === undefined) {
        set.inputValue(text);
      }
      options.onInputValueChange?.({ inputValue: text });
    }
  };

  // Whether a tag may join `tags`; `onValueInvalid` hears why not.
  const accepts = (tag: string, tags: string[]) => {
    const options = latest.current.props;
    const limit = options.max ?? Number.POSITIVE_INFINITY;
    if (tags.length >= limit && !options.allowOverflow) {
      options.onValueInvalid?.({ reason: "rangeOverflow" });
      return "full";
    }
    if (
      options.validate &&
      !options.validate({ inputValue: tag, value: [...tags] })
    ) {
      options.onValueInvalid?.({ reason: "invalidTag" });
      return "invalid";
    }
    if (!options.allowDuplicates && tags.includes(tag)) {
      return "duplicate";
    }
    return "ok";
  };

  // Whether another tag than the one `self` picks has this text.
  const isDuplicate = (
    segments: Segments,
    tag: string,
    self: (segment: Segments[number]) => boolean
  ) =>
    !latest.current.props.allowDuplicates &&
    segments.some(
      (segment) => isToken(segment) && !self(segment) && segment.value === tag
    );

  const focusEditor = () => {
    requestAnimationFrame(() => controller.focus({ at: "end" }));
  };

  const commit = () => {
    const { segments: now, value: tags } = latest.current;
    const tag = sanitize(textOf(now));
    if (!tag) {
      return;
    }
    const verdict = accepts(tag, tags);
    if (verdict !== "full") {
      apply(verdict === "ok" ? textToTag(now, tag) : withoutText(now));
    }
  };

  // Ark's paste: `validate` sees the field's whole text once, then every
  // piece of it becomes a tag, duplicates dropped. Like Ark's, a paste isn't
  // held to `max`; past it the field turns invalid.
  const pasteAsTags = (next: Segments) => {
    const options = latest.current.props;
    const kept = withoutText(next);
    const tags = tagsOf(kept);
    const text = sanitize(textOf(next));
    if (!text) {
      apply(kept);
      return;
    }
    if (
      options.validate &&
      !options.validate({ inputValue: text, value: tags })
    ) {
      options.onValueInvalid?.({ reason: "invalidTag" });
      apply(kept);
      return;
    }
    const added: string[] = [];
    for (const part of text.split(options.delimiter ?? ",")) {
      const tag = sanitize(part);
      if (
        tag &&
        (options.allowDuplicates ||
          !(tags.includes(tag) || added.includes(tag)))
      ) {
        added.push(tag);
      }
    }
    apply([...kept, ...added.map(tokenFor)]);
  };

  const onTokenChange = (
    proposed: Segments,
    details: TokenInputValueChangeDetails
  ) => {
    const { props: options, segments: now } = latest.current;
    // A tag is one line: Shift+Enter and pasted line breaks don't make another.
    if (
      details.inputType === "insertLineBreak" ||
      details.inputType === "insertParagraph"
    ) {
      details.cancel();
      return;
    }
    const next = proposed.map((segment) =>
      typeof segment === "string" ? segment.replace(/[\r\n]+/g, " ") : segment
    );
    const paste = details.reason === "paste";
    if (paste && options.addOnPaste) {
      pasteAsTags(next);
      return;
    }
    const limit = options.maxLength ?? Number.POSITIVE_INFINITY;
    const text = textOf(next);
    if (text.length <= limit || text.length <= textOf(now).length) {
      apply(next);
    } else if (paste) {
      // A paste is cut to fit, as in an <input>; typing past the limit stops.
      apply([...withoutText(next), text.slice(0, limit)]);
    } else {
      details.cancel();
    }
  };

  const actions: TagsInputActions = {
    blur: () => {
      const behavior = latest.current.props.blurBehavior;
      if (behavior === "add") {
        commit();
      } else if (behavior === "clear") {
        apply(withoutText(latest.current.segments));
      }
    },
    cancelEdit: () => {
      latest.current.editing = null;
      set.editing(null);
      focusEditor();
    },
    commit,
    onTokenChange,
    reportHighlight: (next) => {
      if (latest.current.highlighted !== next) {
        latest.current.highlighted = next;
        set.highlighted(next);
        latest.current.props.onHighlightChange?.({ highlightedValue: next });
      }
    },
    reset: () => apply(rebuild([], latest.current.initialValue, "")),
    startEdit: (tokenId) => {
      if (latest.current.segments.some((s) => isToken(s) && s.id === tokenId)) {
        latest.current.editing = tokenId;
        set.editing(tokenId);
      }
    },
    submitEdit: (draft) => {
      const { editing: tokenId, segments: now } = latest.current;
      const tag = sanitize(draft);
      const edited = (segment: Segments[number]) =>
        isToken(segment) && segment.id === tokenId;
      latest.current.editing = null;
      set.editing(null);
      if (tokenId && !tag) {
        // An emptied tag goes, as Ark's does.
        apply(now.filter((segment) => !edited(segment)));
      } else if (tokenId && !isDuplicate(now, tag, edited)) {
        // An edit into another tag's text keeps the old one, as Ark's does.
        apply(
          now.map((segment) => (edited(segment) ? tokenFor(tag) : segment))
        );
      }
      focusEditor();
    },
  };

  const methods = {
    addValue: (tag: string) => {
      const { segments: now, value: tags } = latest.current;
      const clean = sanitize(tag);
      if (clean && accepts(clean, tags) === "ok") {
        const text = textOf(now);
        apply([...withoutText(now), tokenFor(clean), ...(text ? [text] : [])]);
      }
    },
    clearInputValue: () => apply(withoutText(latest.current.segments)),
    clearValue: (tag?: string) => {
      if (tag === undefined) {
        apply([]);
        focusEditor();
        return;
      }
      const now = latest.current.segments;
      const index = now.findIndex((s) => isToken(s) && s.value === tag);
      if (index !== -1) {
        apply(now.filter((_, i) => i !== index));
      }
    },
    focus: () => controller.focus({ at: "end" }),
    setInputValue: (text: string) =>
      apply(rebuild(latest.current.segments, latest.current.value, text)),
    setValue: (tags: string[]) =>
      apply(rebuild(latest.current.segments, tags, latest.current.inputValue)),
    setValueAtIndex: (index: number, tag: string) => {
      const now = latest.current.segments;
      const target = now.filter(isToken)[index];
      if (
        target &&
        tag &&
        !isDuplicate(now, tag, (segment) => segment === target)
      ) {
        apply(
          latest.current.segments.map((segment) =>
            segment === target ? tokenFor(tag) : segment
          )
        );
      }
    },
  } satisfies Partial<TagsInputApi>;

  return { actions, methods };
};

export const useTagsInput = (props: UseTagsInputProps = {}): TagsInputApi => {
  const {
    value: valueProp,
    defaultValue,
    inputValue: inputValueProp,
    defaultInputValue = "",
    max = Number.POSITIVE_INFINITY,
    disabled = false,
    readOnly = false,
    id,
  } = props;
  const generatedId = React.useId();
  const baseId = id ?? generatedId;
  const [initialValue] = React.useState(() => defaultValue ?? []);
  const [valueState, setValueState] = React.useState(initialValue);
  const [inputState, setInputState] = React.useState(defaultInputValue);
  const value = valueProp ?? valueState;
  const inputValue = inputValueProp ?? inputState;
  const [segments, setSegments] = React.useState<Segments>(() =>
    withIds(baseId, rebuild([], value, inputValue))
  );
  const [editing, setEditing] = React.useState<string | null>(null);
  const [highlighted, setHighlighted] = React.useState<string | null>(null);
  const [controller] = React.useState(createTokenInputController);

  // Tags or text set from outside (a controlled prop) win over the editor's.
  let current = segments;
  if (!sameTags(tagsOf(segments), value) || textOf(segments) !== inputValue) {
    current = withIds(baseId, rebuild(segments, value, inputValue));
    setSegments(current);
  }

  const latest = React.useRef<Latest>({
    baseId,
    editing,
    highlighted,
    initialValue,
    inputValue,
    props,
    segments: current,
    value,
  });
  latest.current = {
    baseId,
    editing,
    highlighted,
    initialValue,
    inputValue,
    props,
    segments: current,
    value,
  };

  const { actions, methods } = React.useMemo(
    () =>
      createActions(
        latest,
        {
          editing: setEditing,
          highlighted: setHighlighted,
          inputValue: setInputState,
          segments: setSegments,
          value: setValueState,
        },
        controller
      ),
    [controller]
  );

  const interactive = !(disabled || readOnly);
  const invalid = Boolean(props.invalid) || value.length > max;
  const tokens = current.filter(isToken);

  const api: TagsInputApi = {
    ...methods,
    atMax: value.length >= max,
    count: value.length,
    empty: value.length === 0,
    getItemState: (item) => {
      const token = tokens[Number(item.index)];
      return {
        disabled: Boolean(item.disabled) || disabled,
        editing: token !== undefined && token.id === editing,
        highlighted: highlighted === item.value,
        id: token?.id ?? `${baseId}-${item.value}`,
      };
    },
    inputValue,
    value,
    valueAsString: value.join(", "),
  };
  internals.set(api, {
    actions,
    controller,
    editing,
    interactive,
    invalid,
    props,
    segments: current,
  });
  return api;
};

export const useTagsInputContext = () => {
  const api = React.useContext(TagsInputApiContext);
  if (!api) {
    throw new Error(
      "useTagsInputContext must be used inside TagsInput or TagsInputRootProvider."
    );
  }
  return api;
};

/** Hands the tags input's api to a function child, as `{({ value }) => …}`. */
export const TagsInputContext = (props: {
  children: (api: TagsInputApi) => React.ReactNode;
}) => <>{props.children(useTagsInputContext())}</>;

const useInternal = () => {
  const api = useTagsInputContext();
  const internal = internals.get(api);
  if (!internal) {
    throw new Error("The tags input's api didn't come from useTagsInput.");
  }
  return { api, internal };
};

interface TagsInputRootProviderProps
  extends Omit<React.ComponentProps<"div">, "defaultValue">,
    TagsInputSizeProps {
  /**
   * Whether to show the clear button.
   *
   * @default true
   */
  showClear?: boolean;
  /** The api from `useTagsInput`. */
  value: TagsInputApi;
}

const RootFrame = (
  props: Omit<TagsInputRootProviderProps, "showClear"> & {
    "data-slot": string;
    control: React.ReactNode;
  }
) => {
  const {
    value: api,
    size = "md",
    className,
    control,
    "data-slot": slot,
    ...rest
  } = props;
  const internal = internals.get(api);
  const registry = React.useRef(new Map<string, ItemRegistration>());
  const hiddenRef = React.useRef<HTMLInputElement>(null);
  if (!internal) {
    throw new Error(
      "TagsInputRootProvider's value must come from useTagsInput."
    );
  }
  const { props: options } = internal;
  const { reset } = internal.actions;

  React.useEffect(() => {
    const form = hiddenRef.current?.form;
    if (!form) {
      return;
    }
    const onReset = () => reset();
    form.addEventListener("reset", onReset);
    return () => form.removeEventListener("reset", onReset);
  }, [reset]);

  return (
    <TagsInputApiContext.Provider value={api}>
      <ItemsContext.Provider value={registry}>
        <div
          className={cn(
            "group/tags-input flex w-full flex-col gap-2",
            className
          )}
          data-disabled={options.disabled ? "" : undefined}
          data-empty={api.empty ? "" : undefined}
          data-invalid={internal.invalid ? "" : undefined}
          data-readonly={options.readOnly ? "" : undefined}
          data-size={size}
          data-slot={slot}
          id={options.ids?.root}
          {...rest}
        >
          <TokenInput
            controller={internal.controller}
            disabled={options.disabled}
            onValueChange={internal.actions.onTokenChange}
            readOnly={options.readOnly}
            renderToken={(token) => <TagToken token={token} />}
            tokenDeletion="select"
            value={internal.segments}
          >
            {control}
          </TokenInput>
          <input
            disabled={options.disabled}
            form={options.form}
            hidden
            id={options.ids?.hiddenInput}
            name={options.name}
            readOnly
            ref={hiddenRef}
            required={options.required}
            type="text"
            value={api.valueAsString}
          />
        </div>
      </ItemsContext.Provider>
    </TagsInputApiContext.Provider>
  );
};

interface TagsInputProps
  extends UseTagsInputProps,
    TagsInputSizeProps,
    Omit<
      React.ComponentProps<"div">,
      keyof UseTagsInputProps | "children" | "onInvalid"
    > {
  /** The tags, usually from `TagsInputContext`. */
  children?: React.ReactNode;
  /**
   * Whether to show the clear button.
   *
   * @default true
   */
  showClear?: boolean;
}

const hookKeys = [
  "value",
  "defaultValue",
  "onValueChange",
  "inputValue",
  "defaultInputValue",
  "onInputValueChange",
  "onHighlightChange",
  "onValueInvalid",
  "validate",
  "allowDuplicates",
  "sanitizeValue",
  "delimiter",
  "addOnPaste",
  "blurBehavior",
  "max",
  "allowOverflow",
  "maxLength",
  "editable",
  "disabled",
  "readOnly",
  "invalid",
  "required",
  "name",
  "form",
  "placeholder",
  "autoFocus",
  "id",
  "ids",
  "translations",
] as const satisfies readonly (keyof UseTagsInputProps)[];

const splitProps = <T extends UseTagsInputProps>(props: T) => {
  const hook: Record<string, unknown> = {};
  const rest: Record<string, unknown> = {};
  for (const [key, entry] of Object.entries(props)) {
    if ((hookKeys as readonly string[]).includes(key)) {
      hook[key] = entry;
    } else {
      rest[key] = entry;
    }
  }
  return [
    hook as UseTagsInputProps,
    rest as Omit<T, keyof UseTagsInputProps>,
  ] as const;
};

export const TagsInput = (props: TagsInputProps) => {
  const [hook, rest] = splitProps(props);
  const { size = "md", showClear, children, ...element } = rest;
  const api = useTagsInput({ ...hook, editable: hook.editable ?? false });

  return (
    <RootFrame
      control={
        <TagsInputControl showClear={showClear} size={size}>
          {children}
          <TagsInputInput />
        </TagsInputControl>
      }
      data-slot="tags-input"
      size={size}
      value={api}
      {...element}
    />
  );
};

export const TagsInputRootProvider = (props: TagsInputRootProviderProps) => {
  const { showClear, size = "md", children, ...rest } = props;

  return (
    <RootFrame
      control={
        <TagsInputControl showClear={showClear} size={size}>
          {children}
        </TagsInputControl>
      }
      data-slot="tags-input-root-provider"
      size={size}
      {...rest}
    />
  );
};

interface TagsInputControlProps
  extends React.ComponentProps<"div">,
    TagsInputSizeProps {
  /**
   * Whether to show the clear button.
   *
   * @default true
   */
  showClear?: boolean;
}

export const TagsInputControl = (props: TagsInputControlProps) => {
  const {
    size = "md",
    showClear = true,
    className,
    children,
    onKeyDownCapture,
    onMouseDown,
    ...rest
  } = props;
  const { api, internal } = useInternal();
  const { props: options } = internal;
  const editorSelector = '[data-slot="token-input-editor"]';

  return (
    // biome-ignore lint/a11y/noNoninteractiveElementInteractions: a press on the control's padding moves focus into its field, which is the keyboard's way in.
    // biome-ignore lint/a11y/useSemanticElements: a <fieldset> would add form semantics and its own border and padding around one field.
    <div
      className={cn(
        inputGroupVariants(),
        inputGroupSizeClassName[size],
        "h-auto in-data-[size=lg]:min-h-9 in-data-[size=sm]:min-h-7 min-h-8",
        "p-1",
        "flex-wrap content-start items-center gap-1",
        // The skin rings the group by its input's slot; this field is the editor.
        "has-[[data-slot=token-input-editor]:focus-visible]:border-ring has-[[data-slot=token-input-editor]:focus-visible]:ring-3 has-[[data-slot=token-input-editor]:focus-visible]:ring-ring/50",
        "data-disabled:pointer-events-none data-disabled:bg-input/50 data-disabled:opacity-64 dark:data-disabled:bg-input/80",
        className
      )}
      data-disabled={options.disabled ? "" : undefined}
      data-invalid={internal.invalid ? "" : undefined}
      data-readonly={options.readOnly ? "" : undefined}
      data-size={size}
      data-slot="tags-input-control"
      id={options.ids?.control}
      onKeyDownCapture={(event) => {
        onKeyDownCapture?.(event);
        const target = event.target as HTMLElement;
        if (
          event.defaultPrevented ||
          event.nativeEvent.isComposing ||
          !target.matches(editorSelector)
        ) {
          return;
        }
        if (event.key === "Enter") {
          // Enter adds the typed tag, or edits the selected one; never a new line or a submit.
          event.preventDefault();
          const modified =
            event.shiftKey || event.metaKey || event.ctrlKey || event.altKey;
          if (modified || !internal.interactive) {
            return;
          }
          const selected = target.querySelector(
            '[data-slot="token-input-host"]:has([data-highlighted])'
          );
          const tokenId = selected?.getAttribute("data-token-id");
          if (tokenId && options.editable !== false) {
            internal.actions.startEdit(tokenId);
          } else {
            internal.actions.commit();
          }
          return;
        }
        if (
          internal.interactive &&
          isDelimiterKey(event.key, options.delimiter ?? ",")
        ) {
          event.preventDefault();
          internal.actions.commit();
        }
      }}
      onMouseDown={(event) => {
        onMouseDown?.(event);
        // The padding around the tags belongs to the field.
        if (event.target === event.currentTarget && internal.interactive) {
          event.preventDefault();
          internal.controller.focus({ at: "end" });
        }
      }}
      role="group"
      {...rest}
    >
      {children}
      {showClear && api.value.length > 0 ? <TagsInputClearTrigger /> : null}
    </div>
  );
};

/** A tag. Inside `TagsInput`, it describes how the tag with its `value` looks. */
interface TagsInputItemProps
  extends Omit<React.ComponentProps<"span">, "children"> {
  children?: React.ReactNode;
  disabled?: boolean;
  /** The tag's position, as the other bases take it. */
  index: number | string;
  /**
   * Whether to show the delete button.
   *
   * @default true
   */
  showDelete?: boolean;
  /** The tag it shows. */
  value: string;
}

export const TagsInputItem = (props: TagsInputItemProps) => {
  const registry = React.useContext(ItemsContext);
  const owner = React.useRef({});
  const { value } = props;
  // The editor renders the tags inside itself, so this records how the tag
  // looks for it rather than rendering in place.
  registry?.current.set(value, { owner: owner.current, props });
  React.useEffect(() => {
    const items = registry?.current;
    const self = owner.current;
    return () => {
      if (items?.get(value)?.owner === self) {
        items.delete(value);
      }
    };
  }, [registry, value]);
  return null;
};

const ReportHighlight = (props: { selected: boolean; value: string }) => {
  const { selected, value } = props;
  const { internal } = useInternal();
  const report = internal.actions.reportHighlight;
  React.useEffect(() => {
    if (selected) {
      report(value);
      return () => report(null);
    }
  }, [report, selected, value]);
  return null;
};

const TagToken = (props: { token: Token }) => {
  const { token } = props;
  const { internal } = useInternal();
  const registry = React.useContext(ItemsContext);
  const item = registry?.current.get(token.value)?.props;
  const editing = internal.editing === token.id;
  const {
    index: _index,
    value: _value,
    showDelete = true,
    disabled,
    className,
    children,
    onDoubleClick,
    ...rest
  } = item ?? ({ index: -1, value: token.value } as TagsInputItemProps);
  const context = React.useMemo(() => ({ editing, token }), [editing, token]);

  return (
    <TokenInputToken
      className={cn(
        "h-6 in-data-[size=lg]:h-7 in-data-[size=sm]:h-5 max-w-full",
        "pr-0.5 in-data-[size=lg]:pl-2 in-data-[size=sm]:pl-1 pl-1.5",
        "my-0.5 inline-flex shrink-0 items-center gap-1 align-top",
        "bg-secondary",
        "in-data-[size=lg]:text-sm text-secondary-foreground text-xs",
        "rounded-md border outline-none",
        "data-highlighted:border-primary/30 data-highlighted:bg-primary/10",
        className
      )}
      data-disabled={disabled ? "" : undefined}
      data-value={token.value}
      onDoubleClick={(event: React.MouseEvent<HTMLSpanElement>) => {
        onDoubleClick?.(event);
        if (
          internal.interactive &&
          internal.props.editable !== false &&
          token.id
        ) {
          internal.actions.startEdit(token.id);
        }
      }}
      render={(element, state) => (
        <span {...element} data-highlighted={state.selected ? "" : undefined}>
          {element.children}
          <ReportHighlight selected={state.selected} value={token.value} />
        </span>
      )}
      {...rest}
    >
      <TokenItemContext.Provider value={context}>
        <TagsInputItemPreview>
          <TagsInputItemText>{children ?? token.label}</TagsInputItemText>
          {showDelete ? <TagsInputItemDeleteTrigger /> : null}
        </TagsInputItemPreview>
        <TagsInputItemInput />
      </TokenItemContext.Provider>
    </TokenInputToken>
  );
};

export const TagsInputItemPreview = (props: React.ComponentProps<"span">) => {
  const { className, ...rest } = props;
  const item = React.useContext(TokenItemContext);

  return (
    <span
      className={cn(
        "inline-flex max-w-full items-center gap-1",
        // Backspace selects a tag before removing it: it shows as highlighted, not as selected text.
        "selection:bg-transparent selection:text-secondary-foreground",
        className
      )}
      data-slot="tags-input-item-preview"
      hidden={item?.editing}
      {...rest}
    />
  );
};

export const TagsInputItemText = (props: React.ComponentProps<"span">) => {
  const { className, ...rest } = props;

  return (
    <span
      className={cn("truncate", className)}
      data-slot="tags-input-item-text"
      {...rest}
    />
  );
};

export const TagsInputItemDeleteTrigger = (
  props: Omit<
    React.ComponentProps<typeof TokenInputTokenRemove>,
    "className"
  > & {
    className?: string;
  }
) => {
  const { className, children, ...rest } = props;

  return (
    // UI SDK's remove part keeps focus in the field and stays out of the
    // accessibility tree: the keyboard's way is Backspace.
    <TokenInputTokenRemove
      className={cn(
        buttonVariants({ size: "icon-xs", variant: "ghost" }),
        inputGroupButtonVariants({ size: "icon-xs" }),
        "in-data-[size=lg]:size-6 in-data-[size=sm]:size-4 size-5",
        "shrink-0 cursor-default",
        "text-muted-foreground",
        "rounded-[calc(var(--radius)-5px)]",
        "[&_svg:not([class*='size-'])]:size-3",
        "hover:text-foreground",
        "data-disabled:pointer-events-none data-readonly:pointer-events-none",
        className
      )}
      data-size="icon-xs"
      data-variant="ghost"
      {...rest}
    >
      {children ?? <XIcon aria-hidden="true" />}
    </TokenInputTokenRemove>
  );
};

// Key presses and typing in the edit field stay out of the editor around it,
// which would otherwise take them as its own (native listeners: React's run
// after the editor's).
const fieldEvents = [
  "beforeinput",
  "input",
  "keydown",
  "keyup",
  "paste",
  "cut",
  "copy",
  "drop",
  "compositionstart",
  "compositionend",
] as const;

export const TagsInputItemInput = (props: React.ComponentProps<"input">) => {
  const { className, ...rest } = props;
  const item = React.useContext(TokenItemContext);
  const { internal } = useInternal();
  const ref = React.useRef<HTMLInputElement>(null);
  const editing = item?.editing ?? false;
  const { submitEdit, cancelEdit } = internal.actions;
  const label = item?.token.label;

  React.useEffect(() => {
    const input = ref.current;
    if (!(editing && input)) {
      return;
    }
    input.value = label ?? "";
    input.focus();
    input.select();
    let done = false;
    const finish = (submit: boolean) => {
      if (done) {
        return;
      }
      done = true;
      if (submit) {
        submitEdit(input.value);
      } else {
        cancelEdit();
      }
    };
    const stop = (event: Event) => {
      event.stopPropagation();
      if (event instanceof KeyboardEvent && event.type === "keydown") {
        if (event.key === "Enter" && !event.isComposing) {
          event.preventDefault();
          finish(true);
        } else if (event.key === "Escape") {
          event.preventDefault();
          finish(false);
        }
      }
    };
    const onBlur = () => finish(false);
    // The editor moves a selection that lands in a tag back out, focus and
    // all; this field's caret is its own.
    const keepSelection = (event: Event) => {
      if (document.activeElement === input) {
        event.stopImmediatePropagation();
      }
    };
    for (const type of fieldEvents) {
      input.addEventListener(type, stop);
    }
    input.addEventListener("blur", onBlur);
    document.addEventListener("selectionchange", keepSelection, true);
    return () => {
      for (const type of fieldEvents) {
        input.removeEventListener(type, stop);
      }
      input.removeEventListener("blur", onBlur);
      document.removeEventListener("selectionchange", keepSelection, true);
    };
  }, [cancelEdit, editing, label, submitEdit]);

  if (!editing) {
    return null;
  }

  return (
    <input
      aria-label={`Edit ${label}`}
      autoCapitalize="none"
      autoComplete="off"
      className={cn(
        inputClassName,
        "rounded-none border-0 bg-transparent shadow-none ring-0 focus-visible:ring-0 disabled:bg-transparent aria-invalid:ring-0 dark:bg-transparent dark:disabled:bg-transparent",
        "px-1 text-xs",
        "h-6 in-data-[size=lg]:h-7 in-data-[size=sm]:h-5",
        "field-sizing-content min-w-8 max-w-full",
        className
      )}
      data-slot="tags-input-item-input"
      ref={ref}
      {...rest}
    />
  );
};

export const TagsInputInput = (
  props: Omit<React.ComponentProps<typeof TokenInputEditor>, "className"> & {
    className?: string;
  }
) => {
  const { className, onBlur, ...rest } = props;
  const { api, internal } = useInternal();
  const { props: options } = internal;
  const id = options.ids?.input;
  const { controller } = internal;
  const [labelledBy, setLabelledBy] = React.useState<string>();

  // A `<label for>` names only form controls, and this field is an editable
  // element: point the field at the label, and let a press on it focus here.
  React.useEffect(() => {
    if (!id) {
      return;
    }
    const labels = [
      ...document.querySelectorAll<HTMLLabelElement>("label"),
    ].filter((label) => label.htmlFor === id);
    if (!labels.length) {
      return;
    }
    for (const [index, label] of labels.entries()) {
      label.id ||= `${id}-label-${index}`;
    }
    setLabelledBy(labels.map((label) => label.id).join(" "));
    const onClick = () => controller.focus({ at: "end" });
    for (const label of labels) {
      label.addEventListener("click", onClick);
    }
    return () => {
      for (const label of labels) {
        label.removeEventListener("click", onClick);
      }
    };
  }, [controller, id]);

  const { autoFocus } = options;
  React.useEffect(() => {
    if (autoFocus) {
      controller.focus({ at: "end" });
    }
  }, [autoFocus, controller]);

  return (
    <TokenInputEditor
      aria-invalid={internal.invalid || undefined}
      aria-labelledby={rest["aria-label"] ? undefined : labelledBy}
      aria-required={options.required || undefined}
      className={cn(
        inputClassName,
        "rounded-none border-0 bg-transparent shadow-none ring-0 focus-visible:ring-0 disabled:bg-transparent aria-invalid:ring-0 dark:bg-transparent dark:disabled:bg-transparent",
        "relative h-auto in-data-[size=lg]:min-h-8 in-data-[size=sm]:min-h-6 min-h-7",
        "min-w-18 max-w-full flex-1 basis-0",
        "whitespace-pre-wrap break-words py-0 in-data-[size=lg]:leading-8 in-data-[size=sm]:leading-6 leading-7",
        // Laid out as the other bases' row: tags from the control's edge, 4px
        // apart, and the text where their input's padding would start it.
        "has-[[data-slot=token-input-host]]:ps-0 [&_[data-slot=token-input-host]:last-of-type]:me-3.5 [&_[data-slot=token-input-host]]:me-1",
        "data-empty:before:pointer-events-none data-empty:before:absolute data-empty:before:text-muted-foreground data-empty:before:content-[attr(aria-placeholder)]",
        "data-disabled:cursor-not-allowed",
        className
      )}
      id={id}
      onBlur={(event: React.FocusEvent<HTMLDivElement>) => {
        onBlur?.(event);
        // A tag's own edit field sits inside the editor.
        if (!event.currentTarget.contains(event.relatedTarget as Node | null)) {
          internal.actions.blur();
        }
      }}
      placeholder={api.empty ? options.placeholder : undefined}
      {...rest}
    />
  );
};

export const TagsInputClearTrigger = (
  props: React.ComponentProps<typeof InputGroupButton>
) => {
  const { className, children, onClick, ...rest } = props;
  const { api, internal } = useInternal();
  const label =
    internal.props.translations?.clearTriggerLabel ?? "Clear all tags";

  return (
    <InputGroupButton
      aria-label={label}
      className={cn(
        "ms-auto shrink-0 text-muted-foreground hover:text-foreground",
        // On the last line of tags, as it sits when they wrap.
        "in-data-[size=lg]:mb-1 in-data-[size=sm]:mb-0 mb-0.5 self-end",
        className
      )}
      disabled={!internal.interactive}
      id={internal.props.ids?.clearBtn}
      onClick={(event) => {
        onClick?.(event);
        api.clearValue();
      }}
      size="icon-xs"
      variant="ghost"
      {...rest}
    >
      {children ?? <XIcon aria-hidden="true" />}
    </InputGroupButton>
  );
};
