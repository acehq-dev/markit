const path = require('path');
const { getDefaultConfig, mergeConfig } = require('@react-native/metro-config');

// The package is used from this checkout, so it must find React where the app does.
const markit = path.resolve(__dirname, '../../platforms/react-native');
module.exports = mergeConfig(getDefaultConfig(__dirname), {
  watchFolders: [markit],
  resolver: { nodeModulesPaths: [path.resolve(__dirname, 'node_modules')], disableHierarchicalLookup: true, unstable_enableSymlinks: true },
});
