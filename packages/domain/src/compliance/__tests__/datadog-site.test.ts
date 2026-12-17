import { describe, expect, it } from "vitest";

import { normaliseSite, webHost } from "../datadog-site.ts";

describe("normaliseSite", () => {
  it("strips the scheme, the api or app prefix and the trailing slashes", () => {
    expect(normaliseSite("https://api.datadoghq.eu/")).toBe("datadoghq.eu");
    expect(normaliseSite("  http://app.datadoghq.com//  ")).toBe("datadoghq.com");
    expect(normaliseSite("datadoghq.com")).toBe("datadoghq.com");
  });

  it("keeps a regional prefix", () => {
    expect(normaliseSite("https://api.us5.datadoghq.com")).toBe("us5.datadoghq.com");
  });
});

describe("webHost", () => {
  it("is the regional site itself for a datadoghq.com region", () => {
    expect(webHost("us5.datadoghq.com")).toBe("us5.datadoghq.com");
    expect(webHost("https://api.us3.datadoghq.com/")).toBe("us3.datadoghq.com");
  });

  it("is app.<site> for every other site", () => {
    expect(webHost("datadoghq.com")).toBe("app.datadoghq.com");
    expect(webHost("https://api.datadoghq.eu")).toBe("app.datadoghq.eu");
    expect(webHost("ap1.datadoghq.eu")).toBe("app.ap1.datadoghq.eu");
  });
});
