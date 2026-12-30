// Copyright 2026 Artur Lima
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// Installs the tap and returns nil, or returns why AVFAudio refused it.
/// AVFAudio raises an NSException when the hardware format changes between reading it and installing
/// the tap. Swift cannot catch one, so in Swift that race ends the app.
NSString *_Nullable OatmealInstallTap(
    AVAudioNode *node, AVAudioNodeBus bus, AVAudioFrameCount bufferSize, AVAudioFormat *_Nullable format, AVAudioNodeTapBlock block);

NS_ASSUME_NONNULL_END
