import fs from 'node:fs';
import path from 'node:path';
import { appTasks, OhosAppContext, OhosPluginId } from '@ohos/hvigor-ohos-plugin';
import { HvigorNode, HvigorPlugin } from '@ohos/hvigor';

function localSignPlugin(): HvigorPlugin {
  return {
    pluginId: 'veloxLocalSignPlugin',
    apply(node: HvigorNode): void {
      const signFile = path.resolve(__dirname, '.sign/sign-config.json5');
      if (!fs.existsSync(signFile)) {
        return;
      }
      const parsed = JSON.parse(fs.readFileSync(signFile, 'utf8'));
      if (!Array.isArray(parsed?.signingConfigs) || parsed.signingConfigs.length === 0) {
        return;
      }
      const appCtx = node.getContext(OhosPluginId.OHOS_APP_PLUGIN) as OhosAppContext | undefined;
      if (!appCtx) {
        return;
      }
      const opt = appCtx.getBuildProfileOpt();
      opt.app.signingConfigs = parsed.signingConfigs;
      if (Array.isArray(opt.app.products)) {
        for (const prod of opt.app.products) {
          if (!prod.signingConfig) {
            prod.signingConfig = parsed.signingConfigs[0].name ?? 'default';
          }
        }
      }
      appCtx.setBuildProfileOpt(opt);
    }
  };
}

export default {
  system: appTasks,
  plugins: [localSignPlugin()]
};
