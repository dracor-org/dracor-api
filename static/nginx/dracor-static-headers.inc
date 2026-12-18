# response headers of the API on dracor.org (CORS), included by
# dracor-static.conf
add_header Access-Control-Allow-Origin "*";
add_header Access-Control-Allow-Methods "GET, POST, OPTIONS, HEAD";
add_header Access-Control-Allow-Credentials "true";
add_header Access-Control-Allow-Headers "Authorization, Origin, X-Requested-With, Content-Type, Accept, DNT";
add_header Access-Control-Max-Age 1728000;
