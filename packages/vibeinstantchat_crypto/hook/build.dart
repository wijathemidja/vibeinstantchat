import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) => build(args, (input, output) async {
  await CBuilder.library(
    name: 'vibeinstantchat_crypto',
    assetName: 'vibeinstantchat_crypto.dart',
    sources: [
      'src/vibeinstantchat_crypto.c',
      'src/mlkem_unit.c',
      'src/look.c',
      'src/third_party/monocypher/monocypher.c',
    ],
    includes: ['src/third_party/mlkem'],
    libraries: [
      if ({OS.android, OS.linux}.contains(input.config.code.targetOS)) 'm',
    ],
  ).run(input: input, output: output);
});
