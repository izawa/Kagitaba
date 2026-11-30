document.getElementById("out").textContent = JSON.stringify(JSON.parse(decodeURIComponent(location.hash.slice(1))), null, 2);
