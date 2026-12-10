# Letter Collector

*An iOS app that turns the letters you walk past into a collection you can make things with.*

Shop signs, menus, receipts, packaging: the city is full of lettering that someone chose, painted or printed for a reason. Letter Collector lets you photograph that lettering, cut each word into single letters, and keep them on a personal shelf, with the original photo, where you found it and when. Then you can turn letters into clean vectors and arrange them into collages and stickers.

<img width="200"  alt="IMG_1234" src="https://github.com/user-attachments/assets/d08e36bc-4ef3-4515-a915-46d144b716d2" />

<img width="200" alt="IMG_1235" src="https://github.com/user-attachments/assets/cb309734-428a-42e8-b057-0dc60633e6b6" />

<img width="200"  alt="IMG_1237" src="https://github.com/user-attachments/assets/fe186fa7-93d2-43db-89f0-779e14061e47" />

<img width="200"  alt="IMG_1236" src="https://github.com/user-attachments/assets/6b9b5cda-ea3f-417d-9611-c07b8ebd6c09" />






---

## What the app does

| Collect | Shelf | Make |
|---|---|---|
| Take a photo (or pick one from your library). The app finds the words, you pick one, check the cut lines, and save its letters. | Every letter you've found, A to Z. Filter by lettering style or colour, see your photos, or see where you found things on a map. | A sticker canvas: add letters or crops on a blank board or a photo, move, scale, rotate and duplicate them, then save or share the image. |

Each letter keeps three things together: the original photo, the cropped letter, and (if you make one) a vector version you can recolour and export as SVG or PNG. Once a letter has a vector, the app also gives you a cutout: the photo crop cut along the vector's outline, so the letter keeps its real texture without the background.

---

## Process: how I got letters out of photos

The hardest part of this project was not the interface. It was getting clean, single letters out of real-world photos, where text is slanted, curved, worn, stacked, or mixed with other things. I tried several approaches before landing on the current one.

### First try: the OCR tool shared by *all text in nyc*

My starting point was [*all text in nyc*](https://alltext.nyc/), Yufeng Zhao's search engine for every word visible in New York's Google Street View images. I tried the [*OCR tool*](https://github.com/yz3440/panoocr) the project shares on my own photos of signs. It is good at telling me what a sign says, but it struggles with shape and position of each letter, especially stylised lettering (hand-painted signs, neon, script).

[First OCR test](https://github.com/Ran2116/360_test)

**Test on images and some results I get:**

<img width="350" alt="Screenshot 2026-12-10 at 02 10 50" src="https://github.com/user-attachments/assets/d0a3b1c5-0527-4a85-89d3-c856078cbb54" />

<img width="350"  alt="Screenshot 2026-12-10 at 02 12 23" src="https://github.com/user-attachments/assets/d23c807c-2ce4-475e-af62-be8d184a0f13" />

<img width="350"  alt="IMG_0131_boxes" src="https://github.com/user-attachments/assets/c1e0bc44-8d27-43ab-a662-a928aa343f16" />

<img width="350"  alt="IMG_0134_boxes" src="https://github.com/user-attachments/assets/12be5e6f-be78-4871-9533-87feac6fa8c7" />

<img width="350"  alt="Screenshot 2026-12-10 at 02 14 52" src="https://github.com/user-attachments/assets/d7d784da-5665-4fd9-bcf5-e2059928769a" />


**What I learned:** reading text and cutting out letters are two different problems.

### Apple Vision: fast vs. accurate

Next I moved to Apple's Vision framework, which runs on the phone. Its fast mode was not usable for signs: it missed or misread most stylised text. Its accurate mode read much better and gave me a box around each word, but it still could not split a word into its letters.

The first version of my app use Apple Vision as the main tool of identifying and cutting the letters

**Where it landed:** Vision (accurate) finds the words → the user picks one → the app **suggests cut lines** by looking for gaps in the ink → the user drags the lines to fix them, can correct the word, and saves the letters. A person stays in the loop, but only to nudge.


### CRAFT: automatic letter detection

I tested CRAFT (a text-detection model that predicts character regions, used through EasyOCR) to see whether letters could be found automatically, without cut lines. It could find character regions on some signs, but not precisely enough: boxes merged neighbouring letters or cut letters in half, and fixing that was more work than placing cut lines. I paused it and went back to the Vision-based flow. 

<img width="350"  alt="IMG_0131_heatmap" src="https://github.com/user-attachments/assets/60abcb5f-f4c6-4023-9a90-d4ae24fc5631" />

<img width="350"  alt="IMG_0131_boxes" src="https://github.com/user-attachments/assets/729ac7e2-7cb6-4ef2-ae61-e8631cb6cfde" />

<img width="350"  alt="Screenshot 2026-12-10 at 02 22 35" src="https://github.com/user-attachments/assets/09c8f0ad-6556-4c47-8b0b-5b1fef80072d" />



### User testing 

I ask my classmates and friends to test my [first prototype](https://github.com/Ran2116/molab-2026-itp-ran/tree/main/final_prototype) (I make some changes later the link shows the updated version)

A user test showed three problems:
- cutting fails on vertical text (but Apple Vision can still recognize what the text says)
- too many detected words on one photo overwhelm people,
- people want to create something based on the letters they find 

So I fix the cutting problem. But for the detection problem, I keep the original setting (I try to let user drag four corners around the text, and then the app straightens it into a strip. Users can choose whether the letters run across or down. But text on two lines and misreads broke it more often than the old flow. So I went back to picking from detected words)

Also, to increase the reliability of the results, I add Gemma 3 running on my own Mac through Ollama to help me double check and fix the result os Apple Vision. It also helps to do the sorting work of letters (categorize them based on typography and color) 

Other things the test changed: a clearer "done" after cutting, the source photo shown on each letter's page, a colour filter on the Shelf, remembered colours in the vector editor, and notes on letters and photos.

### Vectors and Make

Once letters are relatively reliable, I added:
- **Vectors:** each letter can be traced into a vector outline, cleaned up with an eraser or brush, recoloured, and exported. The original photo sits underneath while you edit.
- **Make:** a sticker editor inspired by photo apps like Xingtu: a blank board or a photo background, letters and crops in a pull-up panel (with A–Z tabs), and a canvas that stays the same size whatever you're picking from. Exports are transparent by default.
- **Cutouts:** in Make, square photo crops looked like pasted rectangles next to the vector stickers. Since each vector already knows the letter's outline and where it sits in the crop, I reused it as a mask: the crop is cut along the outline (holes in letters like A and O stay open) and the background becomes transparent. Cutouts are made on the fly from the saved crop and vector, so the original crop is never changed, and a cutout follows the vector if you edit it. On the canvas, cutouts sit with no border or shadow, while vectors keep a white die-cut edge, so the two read differently.

<img width="200"  alt="IMG_1243" src="https://github.com/user-attachments/assets/ded812eb-c43c-486e-996a-fcacbf12f4f5" />
<img width="200" alt="IMG_1242" src="https://github.com/user-attachments/assets/efc8d43d-1533-4950-9017-1a7dcb81bdfa" />
<img width="200"  alt="IMG_1241" src="https://github.com/user-attachments/assets/f410f37f-afa6-4b62-9e26-dc49af825ed4" /> <br>

<img width="200"  alt="IMG_1240" src="https://github.com/user-attachments/assets/b0002cd2-4d46-473c-b4f5-192b41b6b625" />
<img width="200"  alt="IMG_1239" src="https://github.com/user-attachments/assets/0eee2117-8c53-4bb1-9275-96d2ad333620" />
<img width="200"  alt="IMG_1238" src="https://github.com/user-attachments/assets/5aa628a9-2850-4de6-9353-c5b59d18fe40" />


---

## AI in the project

- **Inside the app:** after Vision reads a photo, a vision model (Gemma 3, running on my own Mac through Ollama) quietly re-reads each word crop and corrects misread words, and tags the lettering style (e.g. serif, script, hand-painted) for the Shelf filters. The phone reaches the Mac over a private Tailscale network. If the Mac can't be reached, the app simply uses Vision's reading, so everything still works offline. The AI stays invisible to the user.
- **While building:** I used Claude as a coding and design assistant, mainly for code debugging and quick visual mockups to compare layouts before building them.

---

## Built with

- SwiftUI, SwiftData (iOS 17+)
- Apple Vision (text recognition), AVFoundation (camera), PhotosUI, MapKit
- Ollama + Gemma 3 (optional, local), Tailscale
- Tested along the way: the OCR tool shared by *all text in nyc*, EasyOCR / CRAFT

## Running it

1. Open the project in Xcode and run it on an iPhone (the camera doesn't work in the Simulator).
2. In the target's **Info**, the app needs: Camera, Location When In Use, and Photo Library usage descriptions.
3. Optional AI reader: install [Ollama](https://ollama.com), run `ollama pull gemma3`, start it with `OLLAMA_HOST=0.0.0.0 ollama serve`, and set **OllamaURL** in Info to your Mac's address (e.g. `http://<your-mac-ip>:11434`).

## What's next

- Better handling of curved and vertical text
- A cloud model for automatic letter detection
- Sharing collages and letters with other people

