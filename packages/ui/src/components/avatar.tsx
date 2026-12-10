"use client";

import {
  AvatarFallback as AvatarFallbackPrimitive,
  AvatarImage as AvatarImagePrimitive,
  type AvatarLoadingStatus,
  Avatar as AvatarPrimitive,
} from "@ui-sdk/react/avatar";
import React from "react";
import { cn } from "@hardness/ui/lib/utils";

/** shadcn/ui's shape: a class string and plain children, around UI SDK's part props. */
type WithClassName<T> = Omit<T, "className" | "children"> & {
  className?: string;
  children?: React.ReactNode;
};

type StatusListener = (status: AvatarLoadingStatus) => void;

interface ImageStatus {
  listener: StatusListener | null;
  status: AvatarLoadingStatus | null;
}

/** UI SDK reports the status on the root; the other bases' image takes the callback. */
const ImageStatusContext = React.createContext<ImageStatus | null>(null);

export const Avatar = (
  props: WithClassName<React.ComponentProps<typeof AvatarPrimitive>> & {
    size?: "default" | "sm" | "lg";
  }
) => {
  const { className, size = "default", onLoadingStatusChange, ...rest } = props;
  const [imageStatus] = React.useState<ImageStatus>(() => ({
    listener: null,
    status: null,
  }));

  return (
    <ImageStatusContext.Provider value={imageStatus}>
      <AvatarPrimitive
        className={cn(
          "size-8 rounded-full after:rounded-full data-[size=lg]:size-10 data-[size=sm]:size-6 group/avatar relative flex shrink-0 select-none after:absolute after:inset-0 after:border after:border-border after:mix-blend-darken dark:after:mix-blend-lighten",
          className
        )}
        data-size={size}
        onLoadingStatusChange={(status, details) => {
          imageStatus.status = status;
          imageStatus.listener?.(status);
          onLoadingStatusChange?.(status, details);
        }}
        {...rest}
      />
    </ImageStatusContext.Provider>
  );
};

export const AvatarImage = (
  props: WithClassName<React.ComponentProps<typeof AvatarImagePrimitive>> & {
    /** Runs when the image's loading status changes. */
    onLoadingStatusChange?: StatusListener;
  }
) => {
  const { className, onLoadingStatusChange, ...rest } = props;
  const imageStatus = React.useContext(ImageStatusContext);
  const latest = React.useRef(onLoadingStatusChange);
  const reported = React.useRef<AvatarLoadingStatus | null>(null);
  const listens = onLoadingStatusChange !== undefined;

  React.useLayoutEffect(() => {
    latest.current = onLoadingStatusChange;
  });

  React.useLayoutEffect(() => {
    if (!(imageStatus && listens)) {
      return;
    }
    const listener = (status: AvatarLoadingStatus) => {
      if (status !== reported.current) {
        reported.current = status;
        latest.current?.(status);
      }
    };
    imageStatus.listener = listener;
    // The image binds before this effect runs, so its first status is already in.
    if (imageStatus.status !== null) {
      listener(imageStatus.status);
    }
    return () => {
      if (imageStatus.listener === listener) {
        imageStatus.listener = null;
      }
    };
  }, [imageStatus, listens]);

  return (
    // Until it loads, UI SDK keeps the image in the page, out of sight and
    // out of the layout, so the fallback fills the circle.
    <AvatarImagePrimitive
      className={cn(
        "rounded-full aspect-square size-full object-cover",
        className
      )}
      {...rest}
    />
  );
};

export const AvatarFallback = (
  props: WithClassName<React.ComponentProps<typeof AvatarFallbackPrimitive>>
) => {
  const { className, ...rest } = props;

  return (
    <AvatarFallbackPrimitive
      className={cn(
        "bg-muted text-muted-foreground rounded-full flex size-full items-center justify-center text-sm group-data-[size=sm]/avatar:text-xs",
        className
      )}
      {...rest}
    />
  );
};

export const AvatarBadge = (props: React.ComponentProps<"span">) => {
  const { className, ...rest } = props;

  return (
    <span
      className={cn(
        "bg-primary text-primary-foreground ring-background absolute inset-e-0 bottom-0 z-10 inline-flex select-none items-center justify-center rounded-full bg-blend-color ring-2",
        "group-data-[size=sm]/avatar:size-2 group-data-[size=sm]/avatar:[&>svg]:hidden",
        "group-data-[size=default]/avatar:size-2.5 group-data-[size=default]/avatar:[&>svg]:size-2",
        "group-data-[size=lg]/avatar:size-3 group-data-[size=lg]/avatar:[&>svg]:size-2",
        className
      )}
      data-slot="avatar-badge"
      {...rest}
    />
  );
};

export const AvatarGroup = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "group/avatar-group flex -space-x-2 *:data-[slot=avatar]:ring-2 *:data-[slot=avatar]:ring-background",
        className
      )}
      data-slot="avatar-group"
      {...rest}
    />
  );
};

export const AvatarGroupCount = (props: React.ComponentProps<"div">) => {
  const { className, ...rest } = props;

  return (
    <div
      className={cn(
        "bg-muted text-muted-foreground size-8 rounded-full text-sm group-has-data-[size=lg]/avatar-group:size-10 group-has-data-[size=sm]/avatar-group:size-6 [&>svg]:size-4 group-has-data-[size=lg]/avatar-group:[&>svg]:size-5 group-has-data-[size=sm]/avatar-group:[&>svg]:size-3 relative flex shrink-0 items-center justify-center ring-2 ring-background",
        className
      )}
      data-slot="avatar-group-count"
      {...rest}
    />
  );
};
