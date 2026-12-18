const lwcConfig = require("@salesforce/eslint-config-lwc");
const globals = require("globals");

module.exports = [
  ...lwcConfig.configs.recommended,
  {
    files: ["force-app/main/default/lwc/**/__tests__/*.js"],
    languageOptions: { globals: globals.node },
    rules: {
      "@lwc/lwc/no-unexpected-wire-adapter-usages": "off"
    }
  }
];
