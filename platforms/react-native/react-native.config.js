module.exports = {
  dependency: {
    platforms: {
      android: {
        packageImportPath: 'import dev.markit.react.MarkitPackage;',
        packageInstance: 'new MarkitPackage()',
        libraryName: 'MarkitSpec',
        componentDescriptors: ['MarkitAnswerComponentDescriptor'],
        cmakeListsPath: 'src/main/jni/CMakeLists.txt',
      },
    },
  },
};
