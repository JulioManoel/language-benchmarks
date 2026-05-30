wrk.method = "GET"
wrk.path = "/plaintext"

request = function()
  return wrk.format(nil, wrk.path)
end

response = function(status, headers, body)
  if status ~= 200 or body ~= "Hello World" then
    print("unexpected response:", status, body)
  end
end
