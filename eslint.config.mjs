import js from "@eslint/js";
import tseslint from "typescript-eslint";

export default tseslint.config(
  {
    ignores: [
      "dist/**",
      "coverage/**",
      "reports/**",
      "scripts/**",
      "node_modules/**",
      "*.config.mjs",
      "*.config.ts"
    ]
  },
  js.configs.recommended,
  ...tseslint.configs.strict
);
