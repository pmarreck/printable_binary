const map = JSON.parse(document.getElementById('map').textContent);
connect(Elm.Files.init({node:document.getElementById('work'),flags:location.hash}),map);
