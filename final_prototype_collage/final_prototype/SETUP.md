# LetterCollector · Poet style — new project setup

1. Xcode › New › Project › iOS App (SwiftUI, Storage: None). Minimum iOS 17.
2. Delete the template ContentView.swift. Keep the generated App file; its body should be:
       WindowGroup { ContentView() }
3. Drag all .swift files from this folder into the project (Copy items if needed, add to target).
4. Drag the Fonts folder in too (add to target). Then target › Info › add
   "Fonts provided by application" (UIAppFonts) with 3 items:
       Sunshiney-Regular.ttf
       DMMono-Regular.ttf
       DMMono-Medium.ttf
5. Target › Info, add these rows:
   - Privacy - Camera Usage Description
   - Privacy - Location When In Use Usage Description
   - Privacy - Photo Library Usage Description
   - OllamaURL (String), e.g. http://Ran-MacBook-Pro.local:11434   (optional, for the AI reader)
   - App Transport Security Settings › Allow Local Networking = YES   (if you use Ollama over http)
   - Privacy - Local Network Usage Description   (if you use Ollama)
6. Optional: add the sample photo to Assets with the same name as before.
7. Build settings: copy "Default Actor Isolation = MainActor" and "Member Import Visibility"
   from the old project if Xcode shows actor-isolation errors.
