import type { SVGProps } from "react"
import { MARK_VIEWBOX, MARKS } from "./brand.generated"

type LunaMarkProps = Omit<SVGProps<SVGSVGElement>, "children"> & {
  size?: number
  appearance?: keyof typeof MARKS
}

/** Luna's mark (the Eclipse with Prompt eyes), edge to edge. Markup comes from scripts/mark.mjs via gen-brand. */
export function LunaMark({ size = 28, appearance = "default", ...props }: LunaMarkProps) {
  return (
    <svg
      data-slot="luna-mark"
      viewBox={MARK_VIEWBOX}
      width={size}
      height={size}
      aria-hidden="true"
      {...props}
      dangerouslySetInnerHTML={{ __html: MARKS[appearance] }}
    />
  )
}
